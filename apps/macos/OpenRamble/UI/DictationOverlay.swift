import AppKit
import DictationCore
import SwiftUI

private final class OverlayCommandOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var latestSession: DictationSessionID?
    private var lastAppliedRevision: UInt64 = 0

    func advance(to session: DictationSessionID) {
        lock.lock()
        defer { lock.unlock() }
        guard latestSession.map({ session >= $0 }) ?? true else { return }
        if latestSession != session {
            latestSession = session
            lastAppliedRevision = 0
        }
    }

    func accepts(session: DictationSessionID, revision: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard latestSession == session, revision >= lastAppliedRevision else { return false }
        lastAppliedRevision = revision
        return true
    }
}

/// A panel that can say it is waiting for the model rather than working.
///
/// Separate from `OverlayPresenting` on purpose: this is not a session command
/// and must not travel through the ordering fence, where a queued state
/// command could overwrite it or a wedged window server could hold it.
@MainActor
public protocol EngineWaitPresenting: AnyObject {
    func setWaitingForEngine(_ waiting: Bool)
}

/// A panel that can say the microphone stays live after the key is let go.
///
/// Outside the session fence for the same reason as `EngineWaitPresenting`:
/// it changes what the current panel shows, not which session owns it.
@MainActor
public protocol HandsFreePresenting: AnyObject {
    /// The key that finishes the take, or `nil` once it is no longer hands-free.
    func setHandsFree(finishKey: String?)
}

/// A panel that can show rolling live words recognized while speaking.
///
/// Outside the session fence like `EngineWaitPresenting` and
/// `HandsFreePresenting`: it refines what the current panel displays without
/// taking session ownership.
@MainActor
public protocol LivePreviewPresenting: AnyObject {
    func setLivePreview(_ text: String?)
}

/// A block that can hold words that could not land, and say how that ended.
///
/// Outside the session fence like the two protocols above: the application
/// owns the waiting words, and they outlive the session that produced them.
@MainActor
protocol WaitingWordsPresenting: AnyObject {
    /// A tap of the key, or a click on the block's first button.
    var onWaitingAction: (() -> Void)? { get set }
    /// Later or dismiss, on the block.
    var onWaitingLater: (() -> Void)? { get set }
    /// Pointer entered or left the waiting block (pauses auto-dismiss while reading).
    var onWaitingHoverChange: ((Bool) -> Void)? { get set }
    /// The words that wait, or `nil` once they no longer do.
    func setWaiting(_ waiting: WaitingWords?, key: DictationHotkey)
    func showOutcome(_ outcome: TakeOutcome)
    /// The real key went down or came up: the drawn one follows.
    func setKeyDown(_ down: Bool)
}

/// A small panel showing what's happening with dictation.
///
/// The panel does not take focus: the user dictates to another application, and the
/// focus would break the insert. Pay for this - VoiceOver does not get the panel itself
/// itself, so each state change is also announced out loud. This is not
/// decoration: the application does not have its own window, and there is no other way to find out what
/// the microphone is on, the blind person doesn’t have one either.
@MainActor
public final class DictationOverlay: OverlayPresenting, EngineWaitPresenting, HandsFreePresenting, LivePreviewPresenting {
    private var panel: NSPanel?
    var activePanel: NSPanel? { panel }
    private let model: OverlayModel
    var onWaitingAction: (() -> Void)? {
        get { model.onWaitingAction }
        set { model.onWaitingAction = newValue }
    }
    var onWaitingLater: (() -> Void)? {
        get { model.onWaitingLater }
        set { model.onWaitingLater = newValue }
    }
    var onWaitingHoverChange: ((Bool) -> Void)? {
        get { model.onWaitingHoverChange }
        set { model.onWaitingHoverChange = newValue }
    }
    /// Synchronous issue-order fence shared with nonisolated protocol calls.
    private nonisolated let commandOrder = OverlayCommandOrder()
    /// Subscribe to change the panel size. The panel grows behind the content, and
    /// content changes during dictation.
    ///
    /// Marked `nonisolated(unsafe)` because the subscription is removed by `deinit`, and
    /// it is in an isolated class - outside of isolation. They only touch her from the main point
    /// stream: the panel lives entirely on it.
    nonisolated(unsafe) private var resizeObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var screenObserver: (any NSObjectProtocol)?

    var placement: DictationOverlayPlacement = .top {
        didSet {
            guard oldValue != placement, panel?.isVisible == true else { return }
            position()
        }
    }

    public init(
        announcer: any AccessibilityAnnouncing = SystemAccessibilityAnnouncer(),
        noticeDuration: Duration = .seconds(4)
    ) {
        model = OverlayModel(
            announcer: announcer,
            noticeDuration: noticeDuration
        )
        model.onVisibilityChange = { [weak self] visible in
            if visible {
                self?.showPanel()
            } else {
                self?.hidePanel()
            }
        }
        model.onWordsShownChange = { [weak self] in self?.applyWordsMode() }
    }

    deinit {
        // A subscription left in the notification center survives the owner.
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    nonisolated public func present(_ state: DictationState, elapsed: TimeInterval) async {
        await MainActor.run { model.show(state, elapsed: elapsed) }
    }

    nonisolated public func dismiss() async {
        await MainActor.run { model.hide() }
    }

    @MainActor
    public func setWaitingForEngine(_ waiting: Bool) {
        model.setWaitingForEngine(waiting)
    }

    @MainActor
    public func setHandsFree(finishKey: String?) {
        model.setHandsFree(finishKey: finishKey)
    }

    @MainActor
    public func setLivePreview(_ text: String?) {
        model.setLivePreview(text)
    }

    nonisolated public func presentNotice(_ notice: DictationNotice) async {
        await MainActor.run { model.showNotice(notice) }
    }

    nonisolated public func present(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID
    ) async {
        advance(to: session, revision: 0)
        await present(state, elapsed: elapsed, session: session, revision: 0)
    }

    nonisolated public func dismiss(session: DictationSessionID) async {
        advance(to: session, revision: 0)
        await dismiss(session: session, revision: 0)
    }

    nonisolated public func presentNotice(
        _ notice: DictationNotice,
        session: DictationSessionID
    ) async {
        advance(to: session, revision: 0)
        await presentNotice(notice, session: session, revision: 0)
    }

    nonisolated public func advance(to session: DictationSessionID, revision: UInt64) {
        commandOrder.advance(to: session)
    }

    nonisolated public func present(
        _ state: DictationState,
        elapsed: TimeInterval,
        session: DictationSessionID,
        revision: UInt64
    ) async {
        await MainActor.run {
            guard commandOrder.accepts(session: session, revision: revision) else { return }
            model.show(state, elapsed: elapsed)
        }
    }

    nonisolated public func dismiss(
        session: DictationSessionID,
        revision: UInt64
    ) async {
        await MainActor.run {
            guard commandOrder.accepts(session: session, revision: revision) else { return }
            model.hide()
        }
    }

    nonisolated public func presentNotice(
        _ notice: DictationNotice,
        session: DictationSessionID,
        revision: UInt64
    ) async {
        await MainActor.run {
            guard commandOrder.accepts(session: session, revision: revision) else { return }
            model.showNotice(notice)
        }
    }

    private func showPanel() {
        if panel == nil {
            createPanel(sharingType: .readOnly, ignoresMouseEvents: true)
        }
        applyWordsMode()
        position()
        panel?.orderFrontRegardless()
    }

    private func createPanel(sharingType: NSWindow.SharingType, ignoresMouseEvents: Bool) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 244, height: Bauspiel.Size.capsuleHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .statusBar
        // Capturable on purpose, and this was once the other way round.
        //
        // The panel was excluded from screen capture to keep dictated text
        // out of recordings — but it never shows dictated text: there is no
        // live preview, only the state and, when something fails, the
        // message about it. What the exclusion actually did was make those
        // failure messages unscreenshottable: a person hitting an error
        // could not send a picture of it, and macOS answered their attempt
        // with "Unable to capture window image". It also erased the panel
        // from every demo and screen share of the app.
        //
        // If a live preview is ever added, this decision must be revisited
        // in the same commit.
        // Revisited, as promised: the block now shows dictated words
        // while they wait or preview live, and for exactly that long it leaves captures.
        // See `applyWordsMode`.
        panel.sharingType = sharingType
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // The HUD is status feedback, not a control. It must never eat a click
        // intended for the application underneath it.
        panel.ignoresMouseEvents = ignoresMouseEvents
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = Self.makeContentView(model: model)
        // The window keeps the upper left corner in place when resizing. Width
        // changes when the compact status turns into the recording waveform.
        // Without recalculation, she moved 80 points to the right of the center of the screen -
        // exactly at the moment when a person looks at her. We count by
        // the fact of the size change, and not just a guess about it: the size itself
        // sets SwiftUI, and it is not known here in advance.
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.position() }
        }
        if screenObserver == nil {
            // A Dock move, display reconnect or resolution change can alter
            // `visibleFrame` without resizing this panel.
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.position() }
            }
        }
        self.panel = panel
    }

    /// The block is status feedback and never eats a click, with one
    /// exception: while it holds words it is the thing to press. A
    /// non-activating panel takes that click without becoming key, so the app
    /// the words are meant for keeps the focus the paste needs.
    ///
    /// For the same stretch the block shows what the person said, so it is
    /// kept out of screenshots, recordings and screen shares.
    private func applyWordsMode() {
        guard let panel else { return }
        let hasWaiting = model.waiting != nil
        let showsWords = hasWaiting || !(model.livePreview ?? "").isEmpty
        panel.ignoresMouseEvents = !hasWaiting
        let desired: NSWindow.SharingType = showsWords ? .none : .readOnly
        guard panel.sharingType != desired else { return }
        if desired == .readOnly {
            let level = panel.level
            panel.level = .normal
            panel.sharingType = .readOnly
            panel.level = level
            if panel.sharingType != .readOnly {
                // On macOS 26 WindowServer, once a panel's sharingType becomes
                // `.none`, changing it back to `.readOnly` in place can be
                // ignored. Recreate the panel so error notices stay capturable.
                let wasVisible = panel.isVisible
                panel.orderOut(nil)
                panel.close()
                createPanel(sharingType: .readOnly, ignoresMouseEvents: !hasWaiting)
                position()
                if wasVisible {
                    self.panel?.orderFrontRegardless()
                }
            }
        } else {
            panel.sharingType = .none
        }
    }

    /// The view the panel is sized by.
    ///
    /// The panel grows with its content: waiting words are shown in full,
    /// and a cut-off block is worse than silence.
    ///
    /// The size comes from constraints, not from `.preferredContentSize`. On
    /// macOS 27 that option alone leaves a content view's window at the size
    /// it was created with, so a 384-point block was drawn into a 244-point
    /// panel and clipped on both sides. With these three the hosting view
    /// states its content's size as constraints, and the window follows them.
    static func makeContentView(model: OverlayModel) -> NSView {
        let hosting = NSHostingView(rootView: OverlayView(model: model).followingInterfaceLanguage())
        hosting.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
        return hosting
    }

    private func hidePanel() {
        panel?.orderOut(nil)
    }

    /// Show the panel on the screen where the user is currently working.
    ///
    /// The position is recalculated for each impression: during the time between dictations
    /// the monitor could be turned off or the mouse could move to another one.
    private func position() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }

        let size = panel.frame.size
        panel.setFrameOrigin(
            OverlayPlacementPolicy.origin(
                placement: placement,
                visibleFrame: frame,
                panelSize: size
            )
        )
    }
}

extension DictationOverlay: OverlayPlacementConfiguring {}

extension DictationOverlay: WaitingWordsPresenting {
    func setWaiting(_ waiting: WaitingWords?, key: DictationHotkey) {
        model.key = key
        model.setWaiting(waiting)
    }

    func showOutcome(_ outcome: TakeOutcome) {
        model.showOutcome(outcome)
    }

    func setKeyDown(_ down: Bool) {
        model.isKeyDown = down
    }
}

/// State of the panel: what is written on it, whether it is visible and what has already been said out loud.
///
/// Lives separately from `NSPanel` intentionally. The window requires a graphics session, and
/// display rules - seconds counter, auto-hide message, advertisements for
/// VoiceOver - checked without it.
/// Recording-feedback edge: decoration on top of dictation, so separate protocol,
/// not a kernel extension. The fake overlay in tests records calls.
@MainActor
protocol RecordingFeedbackPresenting: AnyObject {
    func updateInputLevel(_ level: Float)
}

@MainActor
final class OverlayModel: ObservableObject {
    @Published private(set) var state: DictationState = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var notice: DictationNotice?
    /// The voice sign, live over the microphone's level.
    @Published private(set) var skyline = Skyline()
    /// Whether the panel should be on the screen. Shown by its owner.
    @Published private(set) var isVisible = false
    var onVisibilityChange: ((Bool) -> Void)?

    /// Whether the seconds are counting down.
    var isTicking: Bool { timer != nil }

    /// Whether the finished take is waiting for a model load rather than for
    /// recognition. Only the transcribing panel reads it.
    @Published private(set) var isWaitingForEngine = false

    /// The current state has outlasted `OverlayContent.titleDelay` and may
    /// now say what it is.
    @Published private(set) var hasLingered = false

    /// The key that finishes a hands-free take, while one runs.
    @Published private(set) var handsFreeFinishKey: String?

    /// Words that could not land. The application owns them; the block only
    /// shows them.
    @Published private(set) var waiting: WaitingWords? {
        didSet {
            guard (oldValue == nil) != (waiting == nil) else { return }
            onWordsShownChange?()
        }
    }
    /// Rolling words recognized while speaking, cleared on exit.
    @Published private(set) var livePreview: String? {
        didSet {
            let had = !(oldValue ?? "").isEmpty
            let has = !(livePreview ?? "").isEmpty
            guard had != has else { return }
            onWordsShownChange?()
        }
    }
    /// How a waiting take just ended.
    @Published private(set) var outcome: TakeOutcome?
    /// The dictation key, as the block draws and names it.
    @Published var key: DictationHotkey = SettingsDefaults.hotkey
    /// Whether the real key is down: the drawn one goes down with it.
    @Published var isKeyDown = false
    var onWaitingAction: (() -> Void)?
    var onWaitingLater: (() -> Void)?
    var onWaitingHoverChange: ((Bool) -> Void)?
    /// The block started or stopped showing dictated words.
    var onWordsShownChange: (() -> Void)?

    func setWaitingHovered(_ hovered: Bool) {
        onWaitingHoverChange?(hovered)
    }

    var content: OverlayContent {
        OverlayContent.make(
            state: state,
            notice: notice,
            elapsed: elapsed,
            isWaitingForEngine: isWaitingForEngine,
            hasLingered: hasLingered,
            handsFreeFinishKey: handsFreeFinishKey,
            waiting: waiting,
            outcome: outcome,
            livePreview: livePreview,
            key: key
        )
    }

    /// What the panel draws, or `nil` while its window is off screen.
    ///
    /// AppKit ordering the panel out does not remove its retained SwiftUI tree.
    /// Keeping the visibility check here prevents an off-screen view from
    /// continuing a symbol effect, progress indicator, or glass composition.
    var visibleContent: OverlayContent? { isVisible ? content : nil }

    private let announcer: any AccessibilityAnnouncing
    private let noticeDuration: Duration
    private let titleDelay: Duration
    private var reveal: Task<Void, Never>?
    /// Marked `nonisolated(unsafe)` because the timer removes `deinit`, and it has
    /// isolated class - outside of isolation. They touch him only from the main
    /// stream: the panel lives entirely on it.
    nonisolated(unsafe) private var timer: Timer?
    private var startedAt: Date?
    private var autoHide: Task<Void, Never>?
    private var outcomeHide: Task<Void, Never>?
    /// A fixed time for every outcome, so a test need not wait out the real ones.
    private let outcomeDuration: Duration?
    /// A session may finish while a notice owns the panel. Preserve the notice
    /// long enough to be read, then honor that deferred dismissal.
    private var dismissAfterNotice = false
    /// What has already been said out loud. The seconds counter ticks twice per second, and without
    /// of this memory, VoiceOver would repeat the same words until the end of the dictation.
    private var lastAnnouncement: String?
    /// The microphone-open tone belongs to the take, not to each redraw or
    /// each return from a notice.
    private var hasCuedThisTake = false
    /// Going hands-free is the one other moment worth a tone: the key is up
    /// and the microphone stays live.
    private var hasCuedHandsFree = false

    init(
        announcer: any AccessibilityAnnouncing = SystemAccessibilityAnnouncer(),
        noticeDuration: Duration = .seconds(4),
        titleDelay: Duration = OverlayContent.titleDelay,
        outcomeDuration: Duration? = nil
    ) {
        self.announcer = announcer
        self.noticeDuration = noticeDuration
        self.titleDelay = titleDelay
        self.outcomeDuration = outcomeDuration
    }

    deinit {
        // The timer left in the run loop continues to wake up the process and
        // after the death of the owner.
        timer?.invalidate()
        autoHide?.cancel()
        outcomeHide?.cancel()
        reveal?.cancel()
    }

    /// Nothing but waiting words or their outcome keeps the block up at rest.
    private var restsVisible: Bool { waiting != nil || outcome != nil }

    /// The words that wait, or `nil` once they no longer do.
    func setWaiting(_ waiting: WaitingWords?) {
        guard self.waiting != waiting else { return }
        self.waiting = waiting
        guard waiting != nil else {
            if isAtRest, notice == nil { setVisible(restsVisible) }
            return
        }
        // The block is the answer now; whatever it said a moment ago is not.
        livePreview = nil
        clearOutcome()
        cancelAutoHide()
        notice = nil
        dismissAfterNotice = false
        setVisible(true)
        announceContent()
    }

    /// Say how a waiting take ended, then leave.
    func showOutcome(_ outcome: TakeOutcome) {
        clearOutcome()
        waiting = nil
        self.outcome = outcome
        setVisible(true)
        announceContent()
        let duration = outcomeDuration ?? outcome.duration
        outcomeHide = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.outcome = nil
            self.outcomeHide = nil
            self.lastAnnouncement = nil
            if self.isAtRest, self.notice == nil { self.setVisible(self.restsVisible) }
        }
    }

    private func clearOutcome() {
        outcomeHide?.cancel()
        outcomeHide = nil
        outcome = nil
    }

    private var isAtRest: Bool { state == .idle || state == .inserting }

    /// The take is waiting for a model that is still loading.
    func setWaitingForEngine(_ waiting: Bool) {
        guard isWaitingForEngine != waiting else { return }
        isWaitingForEngine = waiting
        // The panel is already on screen showing the transcribing state; this
        // only changes what it says. Re-announcing lets VoiceOver hear the
        // difference between waiting and working, which is the whole point.
        guard state == .transcribing, notice == nil, isVisible else { return }
        announceContent()
    }

    /// The take went hands-free, or stopped being so.
    func setHandsFree(finishKey: String?) {
        guard handsFreeFinishKey != finishKey else { return }
        handsFreeFinishKey = finishKey
        guard state == .listening, notice == nil, isVisible else { return }
        announceContent()
    }

    /// Rolling words heard so far during a take.
    func setLivePreview(_ text: String?) {
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        guard livePreview != normalized else { return }
        livePreview = normalized
    }

    /// Show dictation status.
    func show(_ state: DictationState, elapsed: TimeInterval) {
        // Opening a closed microphone starts a take, even while the last
        // take's notice is still up and its hiding never ran: the new take
        // gets its tone, and the same notice ending it is news again.
        if state == .preparing || state == .listening, !isMicrophoneOpen {
            lastAnnouncement = nil
            hasCuedThisTake = false
            hasCuedHandsFree = false
            livePreview = nil
            // A new take starts at rest. Transcribing keeps the last shape
            // until the capsule folds it, and the clock freezes at release:
            // that is what says the microphone has closed.
            skyline = Self.restingSkyline()
        }
        cancelAutoHide()
        dismissAfterNotice = false
        // A take in progress is the news; how the last one ended is not.
        if state != .idle, state != .inserting { clearOutcome() }
        // A wait belongs to exactly one take. Leaving the flag set would let a
        // finished load narrate the next dictation.
        if state != .transcribing { isWaitingForEngine = false }
        if state != self.state { restartReveal(for: state) }
        self.state = state
        notice = nil
        // Once text is recognized, the destination application is the only
        // useful feedback surface. Do not cover it with a redundant insertion HUD.
        if state == .inserting {
            hide()
            return
        }
        setElapsed(elapsed, ticking: state == .listening)
        setVisible(true)
        announceContent()
    }

    /// Panel shortcut for VoiceOver.
    var accessibilityLabel: String { content.accessibilityLabel }

    func updateInputLevel(_ level: Float) {
        guard state == .listening else { return }
        var next = skyline
        next.hear(level, at: ProcessInfo.processInfo.systemUptime)
        // Publish only a change: most peaks leave every column where it was.
        if next != skyline { skyline = next }
    }

    /// Reduce Motion slows the sign to one change a quarter second.
    private static func restingSkyline() -> Skyline {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return Skyline(hold: reduceMotion ? Bauspiel.Motion.Seconds.skylineStep : Bauspiel.Motion.Seconds.skylineHold)
    }

    /// Show the message and remove it after the specified time.
    func showNotice(_ notice: DictationNotice) {
        // Words that did not land are not a four-second toast. The
        // application hands them to `setWaiting`, where they stay, in full,
        // with their action.
        if notice.recoverableText != nil, notice.wordsDidNotLand { return }
        cancelAutoHide()
        // Keep the recording clock alive behind a transient notice. The notice
        // does not display elapsed time, but returning to the HUD must not lose
        // the seconds during which it was visible.
        setElapsed(elapsed, ticking: state == .listening)
        self.notice = notice
        setVisible(true)
        announceContent()

        let duration = noticeDuration
        autoHide = Task { [weak self] in
            try? await Task.sleep(for: duration)
            // Deferred hiding belongs to its show. Cancellation check
            // required: `try?` swallows it with and without an error
            // the canceled task does not finish sleeping, but wakes up immediately - and
            // removes the next message from the screen.
            guard let self, !Task.isCancelled else { return }
            self.notice = nil
            // The same warning in a later session is new information. Keep
            // de-duplication only for repeated updates within one impression.
            self.lastAnnouncement = nil
            if self.dismissAfterNotice {
                self.finishHiding()
                return
            }
            switch self.state {
            case .preparing, .listening, .transcribing:
                // An unrelated menu action can show a notice while the microphone
                // keeps running. Return to the underlying session instead of
                // silently removing its HUD and elapsed timer.
                self.setElapsed(self.elapsed, ticking: self.state == .listening)
                self.setVisible(true)
                self.announceContent()
            case .idle, .inserting:
                self.setVisible(self.restsVisible)
                if self.restsVisible { self.announceContent() }
            }
        }
    }

    /// Remove the panel.
    ///
    /// The message remains on the screen: the person must have time to read it, but
    /// cleanup after the session comes right after it.
    func hide() {
        setElapsed(elapsed, ticking: false)
        guard notice == nil else {
            dismissAfterNotice = true
            // The take is over, and its microphone with it: a notice held
            // back while the microphone was open can be said now.
            announceContent()
            return
        }
        cancelAutoHide()
        finishHiding()
    }

    private func finishHiding() {
        // Commit the finished state before the visibility callback enters
        // AppKit. A hidden hosting view must not keep describing live work.
        dismissAfterNotice = false
        state = .idle
        isWaitingForEngine = false
        restartReveal(for: .idle)
        setVisible(restsVisible)
        // The next dictation must appear again, even if the state
        // matches the previous one.
        lastAnnouncement = nil
        hasCuedThisTake = false
        hasCuedHandsFree = false
        // Hands-free belongs to one take, like the model wait.
        handsFreeFinishKey = nil
        livePreview = nil
    }

    /// Show elapsed time.
    ///
    /// While recording, the counter drives both the visible duration and the
    /// VoiceOver label without requiring a redraw loop in the menu bar.
    private func setElapsed(_ value: TimeInterval, ticking: Bool) {
        elapsed = value

        guard ticking else {
            timer?.invalidate()
            timer = nil
            startedAt = nil
            return
        }

        guard timer == nil else { return }
        startedAt = Date().addingTimeInterval(-value)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let startedAt = self.startedAt else { return }
                self.elapsed = Date().timeIntervalSince(startedAt)
            }
        }
    }

    /// Titles and words wait out `titleDelay`: nine takes in ten are done by
    /// then, and those never show or say more than the take's shape.
    private func restartReveal(for state: DictationState) {
        reveal?.cancel()
        reveal = nil
        hasLingered = false
        guard state == .preparing || state == .transcribing else { return }
        let delay = titleDelay
        reveal = Task { [weak self] in
            try? await Task.sleep(for: delay)
            // The same rule as the notice timer: a cancelled sleep returns at
            // once, and must not reveal the next state's title early.
            guard let self, !Task.isCancelled else { return }
            self.hasLingered = true
            guard self.notice == nil, self.isVisible else { return }
            self.announceContent()
        }
    }

    /// Delayed hiding of the past impression no longer works.
    private func cancelAutoHide() {
        autoHide?.cancel()
        autoHide = nil
    }

    private func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        onVisibilityChange?(visible)
    }

    private func announceContent() {
        switch content.voice {
        case nil:
            return
        case .cue:
            if !hasCuedThisTake {
                hasCuedThisTake = true
                // Locked before the microphone opened: this tone is the
                // hands-free one as well.
                if content.mark == .handsFree { hasCuedHandsFree = true }
                announcer.playCue()
            } else if content.mark == .handsFree, !hasCuedHandsFree {
                hasCuedHandsFree = true
                announcer.playCue()
            }
        case let .speech(text, urgent):
            // Never into an open microphone, notices included: whatever
            // VoiceOver says now ends up in the transcript.
            guard !isMicrophoneOpen, text != lastAnnouncement else { return }
            lastAnnouncement = text
            announcer.announce(text, urgent: urgent)
        }
    }

    /// A dismissal waiting behind a notice means the take has ended, whatever
    /// state the panel last drew.
    private var isMicrophoneOpen: Bool {
        (state == .preparing || state == .listening) && !dismissAfterNotice
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        if let content = model.visibleContent {
            block(content)
        } else {
            // Preserve the panel's initial preferred size for placement while
            // removing every animated and composited child from the retained
            // host view. In bottom placement, collapsing the height would put
            // the first expanded frame below the visible screen.
            Color.clear.frame(
                width: model.content.panelWidth ?? Bauspiel.Size.capsuleMinWidth,
                height: Bauspiel.Size.capsuleHeight
            )
        }
    }

    /// Regular glass, nearly opaque. One line is the capsule, as wide as what
    /// it holds; more than a line is a panel.
    @ViewBuilder
    private func block(_ content: OverlayContent) -> some View {
        let isWaiting = content.waiting != nil
        let inner = Group {
            if let waiting = content.waiting {
                waitingWords(waiting)
            } else if content.tone != nil || content.outcome != nil {
                line(content)
            } else {
                take(content)
            }
        }
        Group {
            if let width = content.panelWidth {
                inner.frame(width: width, alignment: .leading)
            } else {
                inner
                    .frame(minWidth: Bauspiel.Size.capsuleMinWidth, maxWidth: Bauspiel.Size.capsuleMaxWidth)
                    .fixedSize()
            }
        }
        .glassBlock(content.usesPanel ? .panel : .capsule)
        .accessibilityElement(children: isWaiting ? .contain : .ignore)
        .accessibilityLabel(model.accessibilityLabel)
    }

    // MARK: A take

    /// Sign and clock: one capsule from key-down to text. The voice sign moves
    /// with the microphone while it is live and folds right to left when it
    /// closes; the dots move only on a long wait.
    private func take(_ content: OverlayContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if content.mark == .working {
                    WritingDots(dot: 8)
                } else {
                    SkylineSign(
                        levels: content.mark == .recording || content.mark == .handsFree
                            ? model.skyline.levels
                            : Skyline.rest,
                        colour: content.mark?.colorRole?.color ?? Bauspiel.Palette.soft3,
                        folds: content.mark == .closed,
                        rests: content.mark?.rests ?? false
                    )
                }
                if let title = content.title {
                    LabelText(title, role: Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Text(elapsedText)
                        .bauspiel(Bauspiel.Typography.heading)
                        .monospacedDigit()
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                        .fixedSize()
                }
                if content.showsKeyCap {
                    KeyCap(title: model.key.shortTitle, isPressed: model.isKeyDown)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(height: Bauspiel.Size.capsuleHeight)

            if let preview = content.livePreview, !preview.isEmpty {
                Rectangle()
                    .fill(Bauspiel.Palette.soft3)
                    .frame(height: 1)
                    .padding(.horizontal, 16)
                    .accessibilityHidden(true)

                Text(preview)
                    .bauspiel(Bauspiel.Typography.wordsSmall)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
            }
        }
    }

    // MARK: A notice, or how waiting ended

    /// The sign and its words: "no microphone", "kept". A notice that is a
    /// sentence is set as one, in the system face, in a panel.
    @ViewBuilder
    private func line(_ content: OverlayContent) -> some View {
        let words = content.title ?? content.outcome?.message ?? ""
        HStack(alignment: content.titleIsLabel ? .center : .firstTextBaseline, spacing: 12) {
            if let glyph = content.glyph {
                if content.titleIsLabel {
                    DoneOrSign(glyph: glyph)
                } else {
                    StateGlyphView(glyph: glyph, size: 16)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                }
            }
            if content.titleIsLabel {
                LabelText(words, role: Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Text(words)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .padding(.vertical, content.titleIsLabel ? 0 : 12)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
    }

    // MARK: Words that wait

    @ViewBuilder
    private func waitingWords(_ waiting: WaitingWords) -> some View {
        if waiting.isCopied {
            copiedWords(waiting)
        } else {
            uncopiedWaitingWords(waiting)
        }
    }

    /// Copied: the done sign and "copied", the key that pastes, a close
    /// block; then the words, three lines at most.
    private func copiedWords(_ waiting: WaitingWords) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SignView(sign: .done, size: 18)
                HStack(spacing: 6) {
                    LabelText(L10n.tr("Copied"), role: Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize()
                    if let detail = waiting.copiedDetail {
                        Text(detail)
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 8)

                KeyCap(title: "⌘V")
                    .accessibilityHidden(true)

                Button {
                    model.onWaitingLater?()
                } label: {
                    ToolIcon(symbol: "xmark", size: Bauspiel.Size.icon)
                }
                .buttonStyle(IconBlockButtonStyle())
                .accessibilityLabel(L10n.tr("Dismiss"))
                .accessibilityHint(L10n.tr("Keeps the words on your clipboard and in History"))
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)

            VStack(alignment: .leading, spacing: 6) {
                Text(waiting.words)
                    .bauspiel(Bauspiel.Typography.wordsSmall)
                    .lineLimit(3)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    // Read aloud only on request: the label names the state, and
                    // the words belong to the person, not to the room.
                    .accessibilityLabel(L10n.tr("Your words"))
                    .accessibilityValue(waiting.words)

                if let note = waiting.note {
                    Text(note)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .onHover { hovering in
            model.setWaitingHovered(hovering)
        }
    }

    /// Not pasted: the reason first, in ink, beside the needs-you sign; the
    /// words, three lines at most; then the one action on the dictation key
    /// and the quiet way to keep them for later.
    private func uncopiedWaitingWords(_ waiting: WaitingWords) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonLine(waiting)

            VStack(alignment: .leading, spacing: 6) {
                Text(waiting.words)
                    .bauspiel(Bauspiel.Typography.wordsSmall)
                    .lineLimit(3)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    // Read aloud only on request: the label names the state, and
                    // the words belong to the person, not to the room.
                    .accessibilityLabel(L10n.tr("Your words"))
                    .accessibilityValue(waiting.words)

                if let note = waiting.note {
                    Text(note)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: Bauspiel.Size.buttonGap) {
                Button {
                    model.onWaitingAction?()
                } label: {
                    HStack(spacing: 8) {
                        KeyCap(title: model.key.shortTitle, isPressed: model.isKeyDown, onInk: true)
                        Text(waiting.actionVerb)
                    }
                }
                .buttonStyle(InkButtonStyle())
                .accessibilityLabel(
                    waiting.action == .copy ? L10n.tr("Copy") : L10n.tr("Paste")
                )
                laterButton
                Spacer(minLength: 0)
            }
        }
        .padding(16)
    }

    private func reasonLine(_ waiting: WaitingWords) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StateGlyphView(glyph: waiting.glyph, size: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(waiting.reason(key: model.key.shortTitle))
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var laterButton: some View {
        Button(L10n.tr("Later")) { model.onWaitingLater?() }
            .buttonStyle(QuietButtonStyle())
            .accessibilityHint(L10n.tr("Keeps the words in History"))
    }

    private var elapsedText: String {
        let total = Int(max(0, model.elapsed).rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The done sign arriving: from 0.8 scale on the release spring, and it holds.
/// Reduce Motion lets it simply be there. Any other sign stands still.
private struct DoneOrSign: View {
    let glyph: StateGlyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        let isDone = glyph.colorRole == .success
        StateGlyphView(glyph: glyph, size: isDone ? 18 : 20)
            .scaleEffect(isDone && !arrived && !reduceMotion ? Bauspiel.Motion.doneScale : 1)
            .opacity(isDone && !arrived && !reduceMotion ? 0 : 1)
            .onAppear {
                withAnimation(Bauspiel.Motion.doneIn) { arrived = true }
            }
    }
}

/// The voice sign, live: the family's five solid columns, drawn at the
/// capsule's scale (the 30 × 24 sign at 4/3, the size of the writing dots).
/// Each column stands one to five steps tall on one line, and the tallest
/// fills the sign's box, so a full sign sits on the capsule's axis. At rest,
/// before sound arrives or while the model loads, the five lie flat and grey
/// on that axis. When the microphone closes the columns fold to rest from
/// right to left within 0.3 s.
struct SkylineSign: View {
    let levels: [Int]
    let colour: Color
    var folds = false
    /// The flat grey row on the axis, in place of the live columns.
    var rests = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    /// After the fold the flat row goes too: by 300 ms after let-go the sign
    /// is gone, and nothing is coloured until the dots or the capsule leaves.
    @State private var isGone = false

    /// Grey, not a colour; Increase Contrast darkens it to the grey of words.
    private var restColour: Color {
        contrast == .increased ? Bauspiel.Palette.grey : Bauspiel.Palette.soft3
    }

    /// One unit of the family's 30 × 24 drawing, at the capsule's size.
    private static let unit: CGFloat = 4.0 / 3.0
    /// A column is 4 units wide, 2 apart, and 3 units taller per level.
    private static let columnWidth = 4 * unit
    private static let columnGap = 2 * unit
    private static let step = 3 * unit
    private static let radius = 0.5 * unit
    /// The tallest column, level five: the sign's box.
    private static let boxHeight = CGFloat(Skyline.blocks + 1) * step
    private static let boxWidth = 5 * columnWidth + 4 * columnGap

    var body: some View {
        ZStack {
            row(Skyline.rest, colour: restColour, alignment: .center)
                .opacity(rests ? 1 : 0)
            row(levels, colour: colour, alignment: .bottom, animated: true)
                .opacity(rests ? 0 : 1)
        }
        .frame(width: Self.boxWidth, height: Self.boxHeight)
        .animation(.linear(duration: Bauspiel.Motion.Seconds.crossFade), value: rests)
        .animation(.linear(duration: Bauspiel.Motion.Seconds.crossFade), value: colour)
        .opacity(isGone ? 0 : 1)
        .task(id: folds) {
            isGone = false
            guard folds else { return }
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.skylinePack - 0.06))
            }
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: 0.06)) { isGone = true }
        }
        .accessibilityHidden(true)
    }

    private func row(_ levels: [Int], colour: Color, alignment: VerticalAlignment, animated: Bool = false) -> some View {
        HStack(alignment: alignment, spacing: Self.columnGap) {
            ForEach(levels.indices, id: \.self) { column in
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .fill(colour)
                    .frame(width: Self.columnWidth, height: CGFloat(levels[column] + 1) * Self.step)
                    .animation(animated ? animation(for: column) : nil, value: levels[column])
            }
        }
        .frame(maxHeight: .infinity, alignment: Alignment(horizontal: .center, vertical: alignment))
    }

    private func animation(for column: Int) -> Animation? {
        if reduceMotion { return nil }
        guard folds else { return .linear(duration: 0.04) }
        let step = Bauspiel.Motion.Seconds.skylinePack / Double(levels.count)
        return .easeOut(duration: step).delay(Double(levels.count - 1 - column) * step)
    }
}

/// Writing: three blue dots land left to right, 60 ms apart with a 4 pt drop
/// in 120 ms, then one at a time hops 3 pt, 300 ms each, in a 900 ms loop.
/// Reduce Motion: the dots stay put and pulse, once a second.
struct WritingDots: View {
    /// A dot's width: 8 in the capsule, 6 beside a line of text.
    var dot: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            HStack(spacing: dot / 2) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Bauspiel.Palette.blue)
                        .frame(width: dot, height: dot)
                        .offset(y: reduceMotion ? 0 : offset(dot: index, at: time))
                        .opacity(opacity(dot: index, at: time))
                }
            }
        }
        .onAppear { start = Date() }
        .accessibilityHidden(true)
    }

    private func offset(dot: Int, at time: TimeInterval) -> CGFloat {
        let seconds = Bauspiel.Motion.Seconds.self
        let landing = time - Double(dot) * seconds.dotsStagger
        if landing < seconds.dotsLand {
            let progress = max(0, landing) / seconds.dotsLand
            return -Bauspiel.Motion.dotsDrop * CGFloat(1 - progress)
        }
        let hopStart = 2 * seconds.dotsLand + Double(dot) * seconds.dotsHop
        guard time >= hopStart else { return 0 }
        let phase = (time - hopStart).truncatingRemainder(dividingBy: seconds.dotsLoop)
        guard phase < seconds.dotsHop else { return 0 }
        return -Bauspiel.Motion.dotsHopHeight * CGFloat(sin(.pi * phase / seconds.dotsHop))
    }

    private func opacity(dot: Int, at time: TimeInterval) -> Double {
        let seconds = Bauspiel.Motion.Seconds.self
        if reduceMotion {
            let phase = (time - Double(dot) * seconds.dotsPulse / 3) / seconds.dotsPulse
            let low = Double(Bauspiel.Motion.pulseLow)
            return low + (1 - low) * (0.5 + 0.5 * cos(2 * .pi * phase))
        }
        let landing = time - Double(dot) * seconds.dotsStagger
        return min(1, max(0, landing / seconds.dotsLand))
    }
}

extension DictationOverlay: RecordingFeedbackPresenting {
    func updateInputLevel(_ level: Float) {
        model.updateInputLevel(level)
    }
}
