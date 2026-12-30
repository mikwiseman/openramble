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

/// Shown calmly inside the active dictation capsule: the pause in a take.
@MainActor
public protocol OverlayModePresenting: AnyObject {
    func setRamblePaused(_ paused: Bool)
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
    var onWaitingDelete: ((WaitingWords) -> Void)? { get set }
    /// Pointer entered or left the waiting block (pauses auto-dismiss while reading).
    var onWaitingHoverChange: ((Bool) -> Void)? { get set }
    /// The words that wait, or `nil` once they no longer do.
    func setWaiting(_ waiting: WaitingWords?, key: DictationHotkey)
    func showOutcome(_ outcome: TakeOutcome)
    /// The real key went down or came up: the drawn one follows.
    func setKeyDown(_ down: Bool)
}

/// A notice card that carries one button back to the application.
@MainActor
protocol NoticeActionPresenting: AnyObject {
    var canTriggerNoticeAction: ((DictationSessionID) -> Bool)? { get set }
    var onNoticeAction: ((DictationSessionID) -> Void)? { get set }
    var onLouderMicrophone: (() -> Void)? { get set }
    /// It was turned up somewhere else: there is nothing left to offer.
    func endLouderOffer()
}

/// "Undo" beside words that Ramble wasn't sure of.
@MainActor
protocol TakeBackPresenting: AnyObject {
    var onTakeBack: (() -> Void)? { get set }
    /// It no longer works: the person has gone on.
    func endTakeBack()
}

/// A quiet post-dictation offer card leading straight to `VoicePage`.
@MainActor
protocol VoiceOfferPresenting: AnyObject {
    var onVoiceOfferAction: ((VoiceOfferKind) -> Void)? { get set }
    var onVoiceOfferNotNow: ((VoiceOfferKind) -> Void)? { get set }
    @discardableResult
    func showVoiceOffer(_ offer: VoiceOffer) -> Bool
    func dismissVoiceOffer()
}

/// The two switches under "Listening", while the pointer rests there. A click turns one while
/// somebody speaks.
@MainActor
protocol SwitchMarksPresenting: AnyObject {
    var onSwitchMark: ((MainSwitch) -> Void)? { get set }
    func showSwitches(_ marks: [SwitchMark])
}

/// A small panel showing what's happening with dictation.
///
/// The panel does not take focus: the user dictates to another application, and the
/// focus would break the insert. Pay for this - VoiceOver does not get the panel itself
/// itself, so each state change is also announced out loud. This is not
/// decoration: the application does not have its own window, and there is no other way to find out what
/// the microphone is on, the blind person doesn’t have one either.
@MainActor
public final class DictationOverlay: OverlayPresenting, EngineWaitPresenting, HandsFreePresenting, LivePreviewPresenting, OverlayModePresenting, TakeShowing {
    private var panel: NSPanel?
    var activePanel: NSPanel? { panel }
    private let model: OverlayModel
    /// Home shows the same dictation while it runs, words and voice.
    var shownTake: OverlayModel { model }
    var onWaitingAction: (() -> Void)? {
        get { model.onWaitingAction }
        set { model.onWaitingAction = newValue }
    }
    var onWaitingLater: (() -> Void)? {
        get { model.onWaitingLater }
        set { model.onWaitingLater = newValue }
    }
    var onWaitingDelete: ((WaitingWords) -> Void)? {
        get { model.onWaitingDelete }
        set { model.onWaitingDelete = newValue }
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

    /// Watches the pointer while there are marks to click, and only then.
    private let pointer = OverlayPointer()

    var placement: DictationOverlayPlacement = .top {
        didSet {
            model.growsUp = placement == .bottom
            guard oldValue != placement, panel?.isVisible == true else { return }
            position()
        }
    }
    var size: DictationOverlaySize {
        get { model.size }
        set { model.size = newValue }
    }

    public init(
        announcer: any AccessibilityAnnouncing = SystemAccessibilityAnnouncer(),
        noticeDuration: Duration = .seconds(4),
        offerDuration: Duration = .seconds(12)
    ) {
        model = OverlayModel(
            announcer: announcer,
            noticeDuration: noticeDuration,
            offerDuration: offerDuration
        )
        model.onVisibilityChange = { [weak self] visible in
            if visible {
                self?.showPanel()
            } else {
                self?.hidePanel()
            }
        }
        model.onWordsShownChange = { [weak self] in self?.applyWordsMode() }
        pointer.onMove = { [weak self] in self?.pointerMoved(to: NSEvent.mouseLocation) }
        pointer.onPress = { [weak self] event in self?.press(event) == true }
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

    @MainActor
    public func setRamblePaused(_ paused: Bool) {
        model.setRamblePaused(paused)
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
        let hasNoticeAction = model.notice?.hasButton == true
        let hasVoiceOffer = model.voiceOffer != nil
        let showsWords = hasWaiting || !(model.livePreview ?? "").isEmpty
        let hasButtons = hasWaiting || hasNoticeAction || hasVoiceOffer || model.outcome == .unsure
        panel.ignoresMouseEvents = !hasButtons && model.pointedSwitch == nil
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
                createPanel(
                    sharingType: .readOnly,
                    ignoresMouseEvents: !hasButtons
                )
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
        pointer.stop()
        panel?.orderOut(nil)
    }

    // MARK: The two switches

    /// They come while the pointer rests on the block. The block lets every click through to the
    /// app below it, also on "Listening". Only right on a switch it takes one, and it knows from
    /// the pointer when that is.
    func pointerMoved(to place: CGPoint) {
        guard let panel, panel.isVisible else { return }
        // SwiftUI counts from the top of the block, AppKit from the foot of the screen.
        let inBlock = CGPoint(x: place.x - panel.frame.minX, y: panel.frame.maxY - place.y)
        let before = model.pointedSwitch
        // Off the block no switch is pointed at any more, and the clicks go to the app below again.
        model.setPointed(panel.frame.contains(place))
        let pointed = model.switchMark(at: inBlock)
        guard pointed != before else { return }
        if pointed != model.pointedSwitch { model.pointedSwitch = pointed }
        applyWordsMode()
    }

    /// Taken before SwiftUI sees it: the dictation key is down, and with Control a click would
    /// be one of the right button.
    private func press(_ event: NSEvent) -> Bool {
        guard let panel, event.window === panel, let one = model.pointedSwitch else { return false }
        model.onSwitchMark?(one)
        return true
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

extension DictationOverlay: SwitchMarksPresenting {
    var onSwitchMark: ((MainSwitch) -> Void)? {
        get { model.onSwitchMark }
        set { model.onSwitchMark = newValue }
    }

    func showSwitches(_ marks: [SwitchMark]) {
        model.showSwitches(marks)
        if marks.isEmpty { pointer.stop() } else { pointer.start() }
        applyWordsMode()
    }
}

/// Where the pointer is, also over other apps. macOS tells everybody who asks; only keys need a
/// permission.
@MainActor
final class OverlayPointer {
    var onMove: (() -> Void)?
    /// Whether the press was for the block.
    var onPress: ((NSEvent) -> Bool)?
    nonisolated(unsafe) private var monitors: [Any] = []

    var isWatching: Bool { !monitors.isEmpty }

    func start() {
        guard monitors.isEmpty else { return }
        let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.onMove?()
        }
        let here = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
            self?.onMove?()
            return event.type == .leftMouseDown && self?.onPress?(event) == true ? nil : event
        }
        // A pointer that only lies where the block comes up points at nothing yet.
        monitors = [elsewhere, here].compactMap(\.self)
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    deinit { monitors.forEach(NSEvent.removeMonitor) }
}

extension DictationOverlay: OverlaySizeConfiguring {
    func showSample() { model.showSample() }
}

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

extension DictationOverlay: NoticeActionPresenting {
    var canTriggerNoticeAction: ((DictationSessionID) -> Bool)? {
        get { model.canTriggerNoticeAction }
        set { model.canTriggerNoticeAction = newValue }
    }

    var onNoticeAction: ((DictationSessionID) -> Void)? {
        get { model.onNoticeAction }
        set { model.onNoticeAction = newValue }
    }

    var onLouderMicrophone: (() -> Void)? {
        get { model.onLouderMicrophone }
        set { model.onLouderMicrophone = newValue }
    }

    func endLouderOffer() { model.endLouderOffer() }
}

extension DictationOverlay: TakeBackPresenting {
    var onTakeBack: (() -> Void)? {
        get { model.onTakeBack }
        set { model.onTakeBack = newValue }
    }

    func endTakeBack() { model.endTakeBack() }
}

extension DictationOverlay: VoiceOfferPresenting {
    var onVoiceOfferAction: ((VoiceOfferKind) -> Void)? {
        get { model.onVoiceOfferAction }
        set { model.onVoiceOfferAction = newValue }
    }

    var onVoiceOfferNotNow: ((VoiceOfferKind) -> Void)? {
        get { model.onVoiceOfferNotNow }
        set { model.onVoiceOfferNotNow = newValue }
    }

    @discardableResult
    func showVoiceOffer(_ offer: VoiceOffer) -> Bool {
        model.showVoiceOffer(offer)
    }

    func dismissVoiceOffer() {
        model.dismissVoiceOffer()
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
    @Published private(set) var notice: DictationNotice? {
        didSet {
            guard (oldValue?.hasButton == true) != (notice?.hasButton == true) else { return }
            onWordsShownChange?()
        }
    }
    /// The take's field of reeds. A new take plants a new one.
    let reeds = ReedMotion(size: .capsule, seed: 3)
    /// How loud the microphone is now, 0 to 1. The reeds ask for it with every
    /// picture, so a voice composes nothing again.
    private(set) var loudness = 0.0
    private var wind = ReedWind()
    private var heardAt: TimeInterval?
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
    /// True while hands-free dictation is paused via Spacebar.
    @Published private(set) var isRamblePaused = false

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
    @Published private(set) var outcome: TakeOutcome? {
        didSet {
            guard (oldValue == .unsure) != (outcome == .unsure) else { return }
            onWordsShownChange?()
        }
    }
    /// Quiet post-dictation offer to teach the person's voice or whisper.
    @Published private(set) var voiceOffer: VoiceOffer? {
        didSet {
            guard (oldValue == nil) != (voiceOffer == nil) else { return }
            onWordsShownChange?()
        }
    }
    /// How large the window is while somebody speaks.
    @Published var size = SettingsDefaults.overlaySize
    /// The window shows itself, with nobody speaking.
    @Published private(set) var isSample = false
    /// The dictation key, as the block draws and names it.
    @Published var key: DictationHotkey = SettingsDefaults.hotkey
    /// Whether the real key is down: the drawn one goes down with it.
    @Published var isKeyDown = false
    var onWaitingAction: (() -> Void)?
    var onWaitingLater: (() -> Void)?
    var onWaitingDelete: ((WaitingWords) -> Void)?
    var onWaitingHoverChange: ((Bool) -> Void)?
    var canTriggerNoticeAction: ((DictationSessionID) -> Bool)?
    var onNoticeAction: ((DictationSessionID) -> Void)?
    var onLouderMicrophone: (() -> Void)?
    var onTakeBack: (() -> Void)?
    var onVoiceOfferAction: ((VoiceOfferKind) -> Void)?
    var onVoiceOfferNotNow: ((VoiceOfferKind) -> Void)?
    /// The switches this person has. They show themselves only while the pointer rests on the block.
    @Published private(set) var switches: [SwitchMark] = []
    @Published private(set) var showsSwitches = false
    /// The one under the pointer.
    @Published var pointedSwitch: MainSwitch?
    /// At the foot of the screen the switches stand over the block, or it would move away.
    @Published var growsUp = false
    /// Who only passes on the way to another app gets no switches in the way.
    var rest = Duration.milliseconds(150)
    private var resting: Task<Void, Never>?
    /// Where they are, from the top left of the panel.
    private var switchPlaces: [MainSwitch: CGRect] = [:]
    var onSwitchMark: ((MainSwitch) -> Void)?
    /// The block started or stopped showing dictated words.
    var onWordsShownChange: (() -> Void)?

    func setWaitingHovered(_ hovered: Bool) {
        onWaitingHoverChange?(hovered)
    }

    var content: OverlayContent {
        if isSample { return .sample(in: size) }
        return OverlayContent.make(
            state: state,
            notice: notice,
            elapsed: elapsed,
            isWaitingForEngine: isWaitingForEngine,
            hasLingered: hasLingered,
            handsFreeFinishKey: handsFreeFinishKey,
            waiting: waiting,
            outcome: outcome,
            livePreview: livePreview,
            key: key,
            isPaused: isRamblePaused,
            size: size,
            voiceOffer: voiceOffer,
            switches: switches
        )
    }

    func showSwitches(_ marks: [SwitchMark]) {
        guard switches != marks else { return }
        switches = marks
        if marks.isEmpty { setPointed(false) }
    }

    /// The pointer came to the block, or left it.
    func setPointed(_ isThere: Bool) {
        guard isThere, !switches.isEmpty else {
            resting?.cancel()
            resting = nil
            if showsSwitches { showsSwitches = false }
            if pointedSwitch != nil { pointedSwitch = nil }
            return
        }
        guard !showsSwitches, resting == nil else { return }
        let rest = rest
        resting = Task { [weak self] in
            try? await Task.sleep(for: rest)
            guard let self, !Task.isCancelled else { return }
            showsSwitches = true
        }
    }

    func place(_ one: MainSwitch, at frame: CGRect) { switchPlaces[one] = frame }

    func switchMark(at point: CGPoint) -> MainSwitch? {
        guard isVisible, showsSwitches else { return nil }
        return content.switches.first { switchPlaces[$0.one]?.contains(point) == true }?.one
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
    private let offerDuration: Duration
    private var reveal: Task<Void, Never>?
    /// Marked `nonisolated(unsafe)` because the timer removes `deinit`, and it has
    /// isolated class - outside of isolation. They touch him only from the main
    /// stream: the panel lives entirely on it.
    nonisolated(unsafe) private var timer: Timer?
    private var startedAt: Date?
    private var autoHide: Task<Void, Never>?
    private var outcomeHide: Task<Void, Never>?
    private var sampleHide: Task<Void, Never>?
    private var offerHide: Task<Void, Never>?
    private var isVoiceOfferHovered = false
    /// Guarantees VoiceOver reads each offer impression strictly once.
    private var announcedVoiceOfferID: UUID?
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
        outcomeDuration: Duration? = nil,
        offerDuration: Duration = .seconds(12)
    ) {
        self.announcer = announcer
        self.noticeDuration = noticeDuration
        self.titleDelay = titleDelay
        self.outcomeDuration = outcomeDuration
        self.offerDuration = offerDuration
    }

    deinit {
        // The timer left in the run loop continues to wake up the process and
        // after the death of the owner.
        timer?.invalidate()
        autoHide?.cancel()
        outcomeHide?.cancel()
        sampleHide?.cancel()
        offerHide?.cancel()
        reveal?.cancel()
        resting?.cancel()
    }

    /// Nothing but waiting words, their outcome, a quiet offer, or a sample
    /// keeps the block up at rest.
    private var restsVisible: Bool { waiting != nil || outcome != nil || voiceOffer != nil || isSample }

    /// Show the window for a moment as it will be. Only when it has nothing
    /// else to say: a dictation that runs shows its new size itself.
    func showSample(for duration: Duration = .seconds(2)) {
        guard isAtRest, notice == nil, waiting == nil, outcome == nil, voiceOffer == nil else { return }
        if !isSample { reeds.clear() }
        isSample = true
        setVisible(true)
        sampleHide?.cancel()
        sampleHide = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.endSample()
            if self.isAtRest, self.notice == nil { self.setVisible(self.restsVisible) }
        }
    }

    private func endSample() {
        sampleHide?.cancel()
        sampleHide = nil
        if isSample { isSample = false }
    }

    /// The words that wait, or `nil` once they no longer do.
    func setWaiting(_ waiting: WaitingWords?) {
        guard self.waiting != waiting else { return }
        self.waiting = waiting
        guard let waiting else {
            if isAtRest, notice == nil { setVisible(restsVisible) }
            return
        }
        // The block is the answer now; whatever it said a moment ago is not.
        endSample()
        if !waiting.isCopied || waiting.isLesson || waiting.note != nil {
            clearVoiceOffer()
        }
        livePreview = nil
        clearOutcome()
        cancelAutoHide()
        notice = nil
        // Replacing a notice cancels its timer, including the pending end
        // of Writing. The waiting words already keep the panel visible.
        if dismissAfterNotice { finishHiding() }
        setVisible(true)
        announceContent()
    }

    /// Say how a waiting take ended, then leave.
    func showOutcome(_ outcome: TakeOutcome) {
        clearOutcome()
        clearVoiceOffer()
        endSample()
        waiting = nil
        self.outcome = outcome
        setVisible(true)
        announceContent()
        hideOutcome(after: outcomeDuration ?? outcome.duration)
    }

    private func hideOutcome(after duration: Duration) {
        outcomeHide?.cancel()
        outcomeHide = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            endOutcome()
        }
    }

    private func endOutcome() {
        clearOutcome()
        lastAnnouncement = nil
        if isAtRest, notice == nil { setVisible(restsVisible) }
    }

    /// Whoever has the pointer on "Undo" is about to press it.
    func setTakeBackHovered(_ hovered: Bool) {
        guard outcome == .unsure else { return }
        if hovered { outcomeHide?.cancel() } else { hideOutcome(after: outcomeDuration ?? .seconds(3)) }
    }

    func triggerTakeBack() {
        guard outcome == .unsure else { return }
        endOutcome()
        onTakeBack?()
    }

    func endTakeBack() {
        if outcome == .unsure { endOutcome() }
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

    func setRamblePaused(_ paused: Bool) {
        guard isRamblePaused != paused else { return }
        isRamblePaused = paused
        loudness = 0
        if state == .listening {
            setElapsed(elapsed, ticking: !paused)
        }
    }

    /// Show dictation status.
    func show(_ state: DictationState, elapsed: TimeInterval) {
        endSample()
        // Opening a closed microphone starts a take, even while the last
        // take's notice is still up and its hiding never ran: the new take
        // gets its tone, and the same notice ending it is news again.
        if state == .preparing || state == .listening, !isMicrophoneOpen {
            lastAnnouncement = nil
            hasCuedThisTake = false
            hasCuedHandsFree = false
            livePreview = nil
            // A new take grows from bare ground. At release the reeds lie
            // down and the clock freezes: that says the microphone has closed.
            reeds.clear()
            wind = ReedWind()
            heardAt = nil
        }
        if state != .listening { loudness = 0 }
        cancelAutoHide()
        dismissAfterNotice = false
        // A take in progress is the news; how the last one ended is not.
        if state != .idle, state != .inserting {
            clearOutcome()
            clearVoiceOffer()
        }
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
        guard state == .listening, !isRamblePaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        loudness = wind.blow(peak: level, for: now - (heardAt ?? now))
        heardAt = now
    }

    /// Show the message and remove it after the specified time.
    func showNotice(_ notice: DictationNotice) {
        // Words that did not land are not a four-second toast. The
        // application hands them to `setWaiting`, where they stay, in full,
        // with their action.
        if notice.wordsDidNotLand, notice.recoverableText != nil || notice.message == waiting?.editFailure { return }
        cancelAutoHide()
        clearVoiceOffer()
        endSample()
        // Keep the recording clock alive behind a transient notice. The notice
        // does not display elapsed time, but returning to the HUD must not lose
        // the seconds during which it was visible.
        setElapsed(elapsed, ticking: state == .listening)
        self.notice = notice
        setVisible(true)
        announceContent()

        // Something to read and to press needs longer than a line.
        let duration = notice.offersLouderMicrophone ? noticeDuration * 2.5 : noticeDuration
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

    /// Show one quiet offer after a finished dictation, reading it once for
    /// VoiceOver and auto-hiding calmly unless hovered. Returns `true` when
    /// presented so callers only count offers the person could actually see.
    @discardableResult
    func showVoiceOffer(_ offer: VoiceOffer) -> Bool {
        guard !isMicrophoneOpen, notice == nil, outcome == nil else { return false }
        if let waiting, !waiting.isCopied || waiting.isLesson || waiting.note != nil { return false }
        if state == .transcribing {
            // The take has already finished in the controller; an async
            // `.dismiss` from `overlayQueue` may still be in flight and will
            // preserve `voiceOffer` via `restsVisible`.
            state = .idle
            loudness = 0
            isWaitingForEngine = false
            restartReveal(for: .idle)
        }
        guard isAtRest else { return false }
        endSample()
        offerHide?.cancel()
        offerHide = nil
        isVoiceOfferHovered = false
        voiceOffer = offer
        setVisible(true)
        if waiting != nil {
            if !isMicrophoneOpen, announcedVoiceOfferID != offer.id {
                announcedVoiceOfferID = offer.id
                lastAnnouncement = offer.accessibilityAnnouncement
                announcer.announce(offer.accessibilityAnnouncement, urgent: false)
            }
        } else {
            announceContent()
        }
        scheduleVoiceOfferHide(after: offerDuration)
        return true
    }

    func setVoiceOfferHovered(_ hovered: Bool) {
        guard isVoiceOfferHovered != hovered else { return }
        isVoiceOfferHovered = hovered
        guard voiceOffer != nil else { return }
        if hovered {
            offerHide?.cancel()
            offerHide = nil
        } else {
            scheduleVoiceOfferHide(after: min(offerDuration, .milliseconds(1800)))
        }
    }

    func triggerVoiceOfferAction() {
        guard let offer = voiceOffer else { return }
        clearVoiceOffer()
        if isAtRest, notice == nil {
            if !restsVisible { lastAnnouncement = nil }
            setVisible(restsVisible)
        }
        onVoiceOfferAction?(offer.kind)
    }

    func dismissVoiceOfferAsNotNow() {
        guard let offer = voiceOffer else { return }
        clearVoiceOffer()
        if isAtRest, notice == nil {
            if !restsVisible { lastAnnouncement = nil }
            setVisible(restsVisible)
        }
        onVoiceOfferNotNow?(offer.kind)
    }

    func dismissVoiceOffer() {
        guard voiceOffer != nil else { return }
        clearVoiceOffer()
        if isAtRest, notice == nil {
            if !restsVisible { lastAnnouncement = nil }
            setVisible(restsVisible)
        }
    }

    private func clearVoiceOffer() {
        offerHide?.cancel()
        offerHide = nil
        isVoiceOfferHovered = false
        voiceOffer = nil
    }

    private func scheduleVoiceOfferHide(after delay: Duration) {
        offerHide?.cancel()
        guard voiceOffer != nil, !isVoiceOfferHovered else {
            offerHide = nil
            return
        }
        offerHide = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.isVoiceOfferHovered, self.voiceOffer != nil else { return }
            self.voiceOffer = nil
            self.offerHide = nil
            if self.isAtRest, self.notice == nil {
                if !self.restsVisible { self.lastAnnouncement = nil }
                self.setVisible(self.restsVisible)
            }
        }
    }

    /// Runs the button on the active notice card and closes the card once its action can begin.
    func triggerNoticeAction() {
        guard let notice, notice.hasButton else { return }
        if let session = notice.readAgainSession, canTriggerNoticeAction?(session) == false { return }
        closeNotice()
        if let session = notice.readAgainSession { onNoticeAction?(session) } else { onLouderMicrophone?() }
    }

    func endLouderOffer() {
        if notice?.offersLouderMicrophone == true { closeNotice() }
    }

    private func closeNotice() {
        cancelAutoHide()
        notice = nil
        lastAnnouncement = nil
        if dismissAfterNotice {
            finishHiding()
        } else {
            switch state {
            case .preparing, .listening, .transcribing:
                setElapsed(elapsed, ticking: state == .listening)
                setVisible(true)
            case .idle, .inserting:
                setVisible(restsVisible)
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
        loudness = 0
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
        isRamblePaused = false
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
            if content.waiting == nil, let offer = content.voiceOffer {
                guard announcedVoiceOfferID != offer.id else { return }
                announcedVoiceOfferID = offer.id
            }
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
    /// What the person chose, or `nil` for the words' own way: see `WaitingWords.standsOpen`.
    @State private var choseToReveal: Bool?
    @State private var showsAllWaitingWords = false

    var body: some View {
        shown
            // Out here, because a block that leaves takes its own watchers with it, and
            // what was opened once stayed open for the next words.
            .onChange(of: model.waiting?.words) { _, _ in
                choseToReveal = nil
                showsAllWaitingWords = false
            }
    }

    @ViewBuilder
    private var shown: some View {
        if let content = model.visibleContent {
            block(content)
        } else {
            // Preserve the panel's initial preferred size for placement while
            // removing every animated and composited child from the retained
            // host view. In bottom placement, collapsing the height would put
            // the first expanded frame below the visible screen.
            Color.clear.frame(
                width: model.content.panelWidth ?? model.size.leastWidth,
                height: model.size.height
            )
        }
    }

    /// The block, and while the pointer rests on it the two switches in one of their own beside
    /// it. So the block itself neither moves nor changes.
    @ViewBuilder
    private func block(_ content: OverlayContent) -> some View {
        let shown = model.showsSwitches ? content.switches : []
        VStack(spacing: 6) {
            if model.growsUp, !shown.isEmpty { named(shown) }
            onlyBlock(content)
                .accessibilityValue(content.switches.map(\.sentence).joined(separator: " "))
                .accessibilityActions {
                    // Without a mouse nobody points there.
                    ForEach(content.switches, id: \.one) { mark in
                        Button(mark.one.title()) { model.onSwitchMark?(mark.one) }
                    }
                }
            if !model.growsUp, !shown.isEmpty { named(shown) }
        }
    }

    private func named(_ switches: [SwitchMark]) -> some View {
        NamedSwitches(switches: switches, pointed: model.pointedSwitch) { model.place($0, at: $1) }
            .glassBlock(.capsule)
    }

    /// Solid, so that nothing behind it can be read. One line is the capsule, as wide as what it
    /// holds; more than a line is a panel.
    @ViewBuilder
    private func onlyBlock(_ content: OverlayContent) -> some View {
        let isInteractive = content.waiting != nil || content.noticeActionTitle != nil || content.voiceOffer != nil || content.outcome == .unsure
        let inner = Group {
            if let waiting = content.waiting {
                waitingWords(waiting, voiceOffer: content.voiceOffer)
            } else if let offer = content.voiceOffer {
                voiceOfferCard(offer)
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
                    .frame(minWidth: content.size.leastWidth, maxWidth: Bauspiel.Size.capsuleMaxWidth)
                    .fixedSize()
            }
        }
        .glassBlock(content.usesPanel ? .panel : .capsule)
        .accessibilityElement(children: isInteractive ? .contain : .ignore)
        .accessibilityLabel(model.accessibilityLabel)
    }

    // MARK: A take

    /// The grass while Ramble listens, because there it shows the voice. While it writes three
    /// calm dots, and in a pause the two bars that everybody knows.
    @ViewBuilder
    private func sign(_ content: OverlayContent) -> some View {
        let field = content.size.reeds, saysIt = content.size.saysWhatHappens
        let place = CGSize(width: saysIt ? WritingDots.size.width : field.width, height: field.size.height)
        switch content.reeds {
        case .listening:
            ReedsView(
                motion: model.reeds, phase: .listening,
                ink: content.hearsYou ? Bauspiel.Palette.live : Bauspiel.Palette.ink,
                sides: field.sides, zoom: field.zoom
            ) { [model] in model.loudness }
                .frame(width: field.width, height: field.size.height)
        case .writing:
            WritingDots(dot: content.size == .tiny ? 4 : 6).frame(width: place.width, height: place.height)
        case .paused:
            PauseBars(height: content.size == .tiny ? 9 : 14).frame(width: place.width, height: place.height)
        case .resting:
            Color.clear.frame(width: place.width, height: place.height)
        }
    }

    @ViewBuilder
    private func take(_ content: OverlayContent) -> some View {
        if content.size.saysWhatHappens {
            takeInWords(content)
        } else {
            takeInReeds(content)
        }
    }

    /// Small and tiny: the reeds have the window to themselves. Words while
    /// they are spoken, for who wants to see them, stand beside the reeds.
    private func takeInReeds(_ content: OverlayContent) -> some View {
        let preview = content.livePreview ?? ""
        return HStack(alignment: preview.isEmpty ? .center : .top, spacing: 0) {
            Group {
                sign(content)
                if content.showsKeyCap {
                    KeyCap(title: model.key.shortTitle, isPressed: model.isKeyDown).padding(.trailing, 8)
                }
                if let resumeKey = content.resumeKey {
                    KeyCap(title: resumeKey).padding(.trailing, 8)
                }
            }
            // As high as a line of the words, so that it stands on the first.
            .frame(minHeight: preview.isEmpty ? content.size.height : Bauspiel.Size.keyCap)
            .accessibilityHidden(true)
            if !preview.isEmpty {
                NewestWords(words: preview, margin: 12)
            }
        }
        .padding(.vertical, preview.isEmpty ? 0 : 8)
        // Beside words also the tiny field keeps the margin of the small one:
        // the edge that is close to it alone is a panel's edge now.
        .padding(.leading, preview.isEmpty ? 0 : DictationOverlaySize.small.reeds.sides - content.size.reeds.sides)
    }

    private func takeInWords(_ content: OverlayContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // A loud voice bends the reeds towards the words beside them.
                sign(content).padding(.trailing, 4)
                if let title = content.title {
                    LabelText(title, role: Bauspiel.Typography.labelCompact)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let timer = content.elapsedTimer {
                    Text(timer)
                        .bauspiel(Bauspiel.Typography.timer)
                        .foregroundStyle(content.title == nil ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .lineLimit(1)
                        .fixedSize()
                }
                if content.showsKeyCap {
                    KeyCap(title: model.key.shortTitle, isPressed: model.isKeyDown)
                        .accessibilityHidden(true)
                }
                if let resumeKey = content.resumeKey {
                    KeyCap(title: resumeKey).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)

            if let preview = content.livePreview, !preview.isEmpty {
                Rectangle()
                    .fill(Bauspiel.Palette.divider)
                    .frame(height: 1)
                    .padding(.horizontal, 16)
                    .accessibilityHidden(true)

                NewestWords(words: preview, margin: 16)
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
        if case let .switched(mark, hint) = content.outcome {
            HStack(spacing: 12) {
                SmallSwitch(isOn: mark.isOn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(words)
                        .bauspiel(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    if let hint {
                        Text(hint)
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                    }
                }
                .fixedSize(horizontal: hint == nil, vertical: true)
            }
            .padding(.leading, 14)
            .padding(.trailing, 18)
            .padding(.vertical, hint == nil ? 0 : 12)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
        } else if let action = content.noticeActionTitle {
            VStack(alignment: .leading, spacing: 10) {
                Text(words)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action) { model.triggerNoticeAction() }
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
            }
            .padding(16)
        } else {
            HStack(alignment: content.titleIsLabel ? .center : .firstTextBaseline, spacing: 12) {
                if let glyph = content.glyph {
                    if content.titleIsLabel {
                        StateGlyphView(glyph: glyph, size: 20)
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
                    if content.outcome == .unsure {
                        Button(L10n.mac("Undo")) { model.triggerTakeBack() }
                            .buttonStyle(SoftButtonStyle(isOnCapsule: true))
                            .fixedSize()
                    }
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
            .onHover { model.setTakeBackHovered($0) }
        }
    }

    // MARK: Quiet voice / whisper offer

    private func voiceOfferCard(_ offer: VoiceOffer) -> some View {
        voiceOfferSection(offer)
            .padding(16)
            .onHover { model.setVoiceOfferHovered($0) }
    }

    private func voiceOfferSection(_ offer: VoiceOffer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(offer.message)
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            FlowRow(spacing: Bauspiel.Size.buttonGap, lineSpacing: 8) {
                Button(offer.actionTitle) { model.triggerVoiceOfferAction() }
                    .buttonStyle(SoftButtonStyle())
                Button(offer.dismissTitle) { model.dismissVoiceOfferAsNotNow() }
                    .buttonStyle(QuietButtonStyle())
            }
        }
    }

    // MARK: Words that wait

    @ViewBuilder
    private func waitingWords(_ waiting: WaitingWords, voiceOffer: VoiceOffer?) -> some View {
        if waiting.isLesson {
            lesson(waiting)
        } else if waiting.isCopied {
            copiedWords(waiting, voiceOffer: voiceOffer)
        } else {
            uncopiedWaitingWords(waiting)
        }
    }

    /// Somebody tried the key out in Ramble's window. The words stand there
    /// already, so the block only says how to go on.
    private func lesson(_ waiting: WaitingWords) -> some View {
        HStack(spacing: 8) {
            SignView(sign: .done, size: 18)
            Text(waiting.reason(key: model.key.shortTitle))
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            closesCopied(waiting)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 12)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
        .onHover { model.setWaitingHovered($0) }
    }

    private func closesCopied(_ waiting: WaitingWords) -> some View {
        Button {
            model.onWaitingLater?()
        } label: {
            ToolIcon(symbol: "xmark", size: Bauspiel.Size.icon)
        }
        .buttonStyle(IconBlockButtonStyle())
        .accessibilityLabel(L10n.tr("Dismiss"))
        .accessibilityHint(waiting.isKeptNowhereElse ? "" : L10n.mac("Keeps the words on your clipboard and in Ramble"))
    }

    /// Copied, the key that pastes and a close button; dictated words stay hidden until Show.
    private func copiedWords(_ waiting: WaitingWords, voiceOffer: VoiceOffer?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SignView(sign: .done, size: 18)
                VStack(alignment: .leading, spacing: 2) {
                    LabelText(L10n.tr("Copied"), role: Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize()
                    if let detail = waiting.copiedDetail {
                        Text(detail)
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .layoutPriority(1)
                .accessibilityElement(children: .combine)

                Spacer(minLength: 8)

                coverButton(waiting)
                    .buttonStyle(QuietButtonStyle())
                    .fixedSize()

                KeyCap(title: "⌘V")
                    .accessibilityHidden(true)

                closesCopied(waiting)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 12)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)

            if reveals(waiting) || waiting.note != nil {
                waitingPreview(waiting)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }

            if let voiceOffer {
                Rectangle()
                    .fill(Bauspiel.Palette.divider)
                    .frame(height: 1)
                    .padding(.horizontal, 16)
                    .accessibilityHidden(true)

                voiceOfferSection(voiceOffer)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        .onHover { hovering in
            model.setWaitingHovered(hovering)
            if voiceOffer != nil { model.setVoiceOfferHovered(hovering) }
        }
    }

    /// Revealed text is capped at four lines with "Show all", keeping the action reachable.
    /// VoiceOver reads the text only once revealed.
    private func waitingPreview(_ waiting: WaitingWords) -> some View {
        let isLong = waiting.words.count > 160 || waiting.words.filter({ $0 == "\n" }).count >= 3
        let words = Text(waiting.words)
            .bauspiel(Bauspiel.Typography.wordsSmall)
            .foregroundStyle(Bauspiel.Palette.ink)
            .lineLimit(showsAllWaitingWords ? nil : 4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(L10n.tr("Your words"))
            .accessibilityValue(waiting.words)

        return VStack(alignment: .leading, spacing: 8) {
            if reveals(waiting) {
                if showsAllWaitingWords {
                    ScrollView { words }
                        .frame(maxHeight: 180)
                } else {
                    words
                    if isLong {
                        Button(L10n.tr("Show all")) {
                            showsAllWaitingWords = true
                        }
                        .buttonStyle(QuietButtonStyle())
                        // Its word starts where the words above it start.
                        .padding(.leading, -Bauspiel.Size.quietPadding)
                    }
                }
            }

            if let note = waiting.note {
                Text(note)
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The reason, the text (hidden until Show is clicked where the person knows it), and the
    /// action attached to the key.
    private func uncopiedWaitingWords(_ waiting: WaitingWords) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonLine(waiting)

            if reveals(waiting) || waiting.note != nil {
                waitingPreview(waiting)
            }

            if let also = waiting.alsoDoes {
                Text(also)
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Bauspiel.Size.buttonGap) {
                if !waiting.standsOpen {
                    coverButton(waiting)
                        .buttonStyle(SoftButtonStyle())
                }

                Button {
                    guard model.waiting == waiting else { return }
                    model.onWaitingAction?()
                } label: {
                    HStack(spacing: 8) {
                        if waiting.keyActs {
                            KeyCap(title: model.key.shortTitle, isPressed: model.isKeyDown, onInk: true)
                        }
                        Text(waiting.actionVerb)
                    }
                }
                .buttonStyle(InkButtonStyle())
                .accessibilityLabel(waiting.actionVerb)
                if waiting.isUnsavedHold {
                    Button(L10n.tr("Delete"), role: .destructive) { model.onWaitingDelete?(waiting) }
                        .buttonStyle(QuietButtonStyle())
                } else if waiting.canKeepForLater {
                    laterButton
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .onHover { hovering in
            if waiting.leavesByItself { model.setWaitingHovered(hovering) }
        }
    }

    private func reveals(_ waiting: WaitingWords) -> Bool { choseToReveal ?? waiting.standsOpen }

    private func coverButton(_ waiting: WaitingWords) -> some View {
        Button(reveals(waiting) ? L10n.tr("Hide") : L10n.tr("Show")) {
            choseToReveal = !reveals(waiting)
            showsAllWaitingWords = false
        }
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
        Button(L10n.tr("Not now")) { model.onWaitingLater?() }
            .buttonStyle(QuietButtonStyle())
            .accessibilityHint(L10n.mac("Keeps the words in Ramble"))
    }
}

extension DictationOverlay: RecordingFeedbackPresenting {
    func updateInputLevel(_ level: Float) {
        model.updateInputLevel(level)
    }
}

/// The newest two lines of a take that is still being spoken. They run the way
/// they are written, whatever the app itself speaks, so "…" stands where the
/// first line begins: at the right in Hebrew.
struct NewestWords: View {
    let words: String
    let margin: CGFloat

    var body: some View {
        LastLines(margin: margin) {
            Text(words)
            Text(verbatim: "–\n–").hidden()
            // Small: at the size of the words it filled the margin and touched the edge.
            Text(verbatim: "…")
                .bauspiel(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
                .accessibilityHidden(true)
        }
        .bauspiel(Bauspiel.Typography.wordsSmall)
        .foregroundStyle(Bauspiel.Palette.ink)
        .clipped()
        .environment(\.layoutDirection, words.runsRightToLeft ? .rightToLeft : .leftToRight)
    }
}

/// The end of a text that grows, as tall as the sample beside it: the newest
/// words are always whole, and the lines above them move up and out. What is
/// left out is said by "…" in the margin of the first line, close to it like
/// any mark of the text, so that no word moves to make room for it.
struct LastLines: Layout {
    var margin: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let text = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width.map { max(0, $0 - 2 * margin) }, height: nil))
        let most = subviews[1].sizeThatFits(.unspecified).height
        return CGSize(width: proposal.width ?? text.width + 2 * margin, height: min(text.height, most))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let words = ProposedViewSize(width: bounds.width - 2 * margin, height: nil)
        let leavesOut = subviews[0].sizeThatFits(words).height > bounds.height + 1
        subviews[0].place(at: CGPoint(x: bounds.minX + margin, y: bounds.maxY), anchor: .bottomLeading, proposal: words)
        subviews[1].place(at: bounds.origin, proposal: .unspecified)
        let line = subviews[1].dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline]
        let dots = subviews[2].dimensions(in: .unspecified)
        subviews[2].place(
            at: CGPoint(
                x: bounds.minX + margin - 2,
                y: leavesOut ? bounds.minY + line - dots[VerticalAlignment.firstTextBaseline] : bounds.maxY + 100
            ),
            anchor: .topTrailing,
            proposal: .unspecified
        )
    }
}
