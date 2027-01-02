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
    /// - Parameter teaches: The person has not seen this key yet, so every size shows it.
    func setHandsFree(finishKey: String?, teaches: Bool)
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
    func resumeRamble()
}

public extension OverlayModePresenting {
    func resumeRamble() { setRamblePaused(false) }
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

/// A question that an AI app asks, and its two buttons. The application owns it.
@MainActor
protocol QuestionPresenting: AnyObject {
    /// The one that they see now and can answer: nothing else stands in its place.
    var visibleQuestion: SpokenQuestion? { get }
    var onAnswer: (() -> Void)? { get set }
    var onNotNow: (() -> Void)? { get set }
    /// - Parameters:
    ///   - question: the one that waits for its answer, or `nil`.
    ///   - answered: the one that the running take answers.
    func setQuestion(_ question: SpokenQuestion?, answered: SpokenQuestion?)
}

/// A notice card that carries one button back to the application.
@MainActor
protocol NoticeActionPresenting: AnyObject {
    var onNoticeAction: ((DictationNotice) -> Void)? { get set }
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

/// The two switches in the block, while the pointer rests there. A click turns one while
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

    /// Watches the pointer while the block is on the screen, and only then.
    private let pointer = OverlayPointer()
    var mouseLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// The block has buttons and takes every click on it.
    private var isCard = false
    /// Display hosting the visible panel, kept stable across mid-take panel recreation
    /// so sweeping the pointer off onto another monitor does not move the take's window.
    private var currentScreenNumber: NSNumber?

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
        noticeDuration: Duration? = nil
    ) {
        model = OverlayModel(announcer: announcer, noticeDuration: noticeDuration)
        model.onVisibilityChange = { [weak self] visible in
            if visible {
                self?.showPanel()
            } else {
                self?.hidePanel()
            }
        }
        model.onWordsShownChange = { [weak self] in self?.applyWordsMode() }
        model.onNextTake = { [weak self] in self?.position() }
        model.onBlockMove = { [weak self] in self?.checkCard() }
        pointer.onMove = { [weak self] event in
            guard let self else { return }
            pointerMoved(to: mouseLocation(), event: event)
        }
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
    public func setHandsFree(finishKey: String?, teaches: Bool) {
        model.setHandsFree(finishKey: finishKey, teaches: teaches)
    }

    @MainActor
    public func setLivePreview(_ text: String?) {
        model.setLivePreview(text)
    }

    @MainActor
    public func setRamblePaused(_ paused: Bool) {
        model.setRamblePaused(paused)
    }

    public func resumeRamble() { model.resumeRamble() }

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
            model.showNotice(notice, ofThisTake: true)
        }
    }

    private func showPanel() {
        if panel == nil {
            createPanel(sharingType: .readOnly, ignoresMouseEvents: true)
        }
        applyWordsMode()
        position()
        panel?.orderFrontRegardless()
        checkCard()
        pointer.start()
    }

    /// There is one small window. The one before goes first, and leaves nothing on the screen.
    private func createPanel(sharingType: NSWindow.SharingType, ignoresMouseEvents: Bool) {
        if let last = self.panel { retire(last) }
        let panel = FloatingPanel.make()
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
        // The HUD is status feedback, not a control. It must never eat a click
        // intended for the application underneath it.
        panel.ignoresMouseEvents = ignoresMouseEvents
        panel.contentView = Self.makeContentView(model: model)
        // The window keeps the upper left corner in place when resizing. Width
        // changes when the compact status turns into the recording waveform.
        // Without recalculation, she moved 80 points to the right of the center of the screen -
        // exactly at the moment when a person looks at her. We count by
        // the fact of the size change, and not just a guess about it: the size itself
        // sets SwiftUI, and it is not known here in advance.
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.position(followMouse: false) }
        }
        if screenObserver == nil {
            // A Dock move, display reconnect or resolution change can alter
            // `visibleFrame` without resizing this panel.
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.position(followMouse: false) }
            }
        }
        self.panel = panel
    }

    /// macOS can keep the last picture of a closed panel on the screen, under the next one. So it is
    /// invisible and empty before it goes, and nothing draws in it any more.
    private func retire(_ panel: NSPanel) {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        panel.alphaValue = 0
        panel.contentView = NSView()
        panel.orderOut(nil)
        panel.close()
        self.panel = nil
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
        let content = model.content
        let showsWords = content.showsDictatedWords, hasButtons = content.hasButtons
        isCard = hasButtons
        if hasButtons {
            checkCard()
        } else {
            panel.ignoresMouseEvents = model.pointedSwitch == nil
        }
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
                createPanel(sharingType: .readOnly, ignoresMouseEvents: panel.ignoresMouseEvents)
                position(followMouse: false)
                if model.isVisible {
                    self.panel?.orderFrontRegardless()
                    checkCard()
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
        let hosting = FloatingHost(rootView: OverlayStage(model: model).followingInterfaceLanguage())
        hosting.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
        return hosting
    }

    private func hidePanel() {
        pointer.stop()
        currentScreenNumber = nil
        panel?.orderOut(nil)
    }

    // MARK: The pointer

    /// A card can move under a stationary pointer. A take only expands on a real move.
    private func checkCard() {
        guard isCard else { return }
        pointerMoved(to: mouseLocation())
    }

    /// While it rests on the block, that says all it can, with the two switches. The block lets
    /// every click through to the app below it, also on "Listening". Only right on a switch it
    /// takes one, and it knows from the pointer when that is.
    func pointerMoved(to place: CGPoint, event: NSEvent.EventType = .mouseMoved) {
        guard let panel, panel.isVisible else { return }
        // SwiftUI counts from the top of the window, AppKit from the foot of the screen.
        let inWindow = CGPoint(x: place.x - panel.frame.minX, y: panel.frame.maxY - place.y)
        let isThere = model.contains(inWindow)
        // The window is larger than the card in it, and a click beside the card is for the app below.
        if isCard {
            let isBeside = panel.frame.contains(place) && !isThere
            panel.ignoresMouseEvents = isBeside
            if isBeside { model.pointerLeft() }
            return
        }
        let before = model.pointedSwitch
        // Off the block no switch is under the pointer any more, and the clicks go to the app below again.
        let hovering = event == .mouseMoved || event == .leftMouseDown && model.isPointedAt
        model.setPointed(isThere && hovering)
        let pointed = model.switchMark(at: inWindow)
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
    private func position(followMouse: Bool = true) {
        guard let panel else { return }
        let screen: NSScreen?
        if !followMouse, let number = currentScreenNumber,
           let staying = NSScreen.screens.first(where: { Self.screenNumber(of: $0) == number }) {
            screen = staying
        } else {
            let mouse = mouseLocation()
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
                ?? NSScreen.main
        }
        currentScreenNumber = screen.flatMap(Self.screenNumber(of:))
        guard let frame = screen?.visibleFrame else { return }

        // The block goes where it belongs, and the margin round it goes beyond.
        let margin = FloatingPanel.margin
        let origin = OverlayPlacementPolicy.origin(
            placement: placement,
            visibleFrame: frame,
            panelSize: panel.frame.insetBy(dx: margin, dy: margin).size
        )
        panel.setFrameOrigin(CGPoint(x: origin.x - margin, y: origin.y - margin))
        checkCard()
    }

    private static func screenNumber(of screen: NSScreen) -> NSNumber? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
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
        applyWordsMode()
    }
}

/// Where the pointer is, also over other apps. macOS tells everybody who asks; only keys need a
/// permission.
@MainActor
final class OverlayPointer {
    var onMove: ((NSEvent.EventType) -> Void)?
    /// Whether the press was for the block.
    var onPress: ((NSEvent) -> Bool)?
    nonisolated(unsafe) private var monitors: [Any] = []

    var isWatching: Bool { !monitors.isEmpty }

    func start() {
        guard monitors.isEmpty else { return }
        let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.onMove?(event.type)
        }
        let here = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { [weak self] event in
            self?.onMove?(event.type)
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
        model.setKeyDown(down)
    }
}

extension DictationOverlay: QuestionPresenting {
    var visibleQuestion: SpokenQuestion? {
        guard let content = model.visibleContent, content.isAsked else { return nil }
        return content.question
    }

    var onAnswer: (() -> Void)? {
        get { model.onAnswer }
        set { model.onAnswer = newValue }
    }
    var onNotNow: (() -> Void)? {
        get { model.onNotNow }
        set { model.onNotNow = newValue }
    }

    func setQuestion(_ question: SpokenQuestion?, answered: SpokenQuestion?) {
        model.setQuestion(question, answered: answered)
    }
}

extension DictationOverlay: NoticeActionPresenting {
    var onNoticeAction: ((DictationNotice) -> Void)? {
        get { model.onNoticeAction }
        set { model.onNoticeAction = newValue }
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

    /// All that this window can say beside the take itself.
    enum Saying: Equatable {
        /// Words that could not land. The application owns them; the block only shows them.
        case waiting(WaitingWords)
        /// An AI app asks. The application owns the question, too.
        case question(SpokenQuestion)
        case notice(DictationNotice)
        /// How a waiting take just ended, or what a click did.
        case outcome(TakeOutcome)
        /// The window shows itself, with nobody speaking.
        case sample
    }

    /// Decides which one is said. Nothing is shown past it.
    @Published private var rule = SmallWindowRule<Saying>()
    var waiting: WaitingWords? { if case let .waiting(words) = rule.said?.saying { words } else { nil } }
    var notice: DictationNotice? { if case let .notice(notice) = rule.said?.saying { notice } else { nil } }
    var outcome: TakeOutcome? { if case let .outcome(outcome) = rule.said?.saying { outcome } else { nil } }
    var isSample: Bool { rule.said?.saying == .sample }
    /// The question that waits. It stays where it is until a press of the key has shown whether it's a tap.
    var asked: SpokenQuestion? {
        if case let .question(question) = isKeyDown ? rule.held : rule.said?.saying { question } else { nil }
    }
    /// The one that the running take answers.
    @Published private(set) var answered: SpokenQuestion?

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
    private var teachesFinishKey = false
    var onFinishKeyShown: ((DictationHotkey) -> Void)?
    /// True while hands-free dictation is paused via Spacebar.
    @Published private(set) var isRamblePaused = false

    /// Rolling words recognized while speaking, cleared on exit.
    @Published private(set) var livePreview: String?
    /// Whether "Show words while I talk" is on. Off by default in the app: words
    /// appear only while the pointer rests on the window.
    @Published private(set) var alwaysShowsLivePreview = true
    /// Setting currently keeping live words hidden, if any.
    @Published private(set) var liveWordsCover: LivePreviewCover?
    /// Only the space survives when changing whose words count clears the preview.
    var expectsLiveWords = false
    /// How large the window is while somebody speaks.
    @Published var size = SettingsDefaults.overlaySize
    /// The dictation key, as the block draws and names it.
    @Published var key: DictationHotkey = SettingsDefaults.hotkey
    /// Whether the real key is down: the drawn one goes down with it.
    @Published private(set) var isKeyDown = false
    var onWaitingAction: (() -> Void)?
    var onWaitingLater: (() -> Void)?
    var onWaitingHoverChange: ((Bool) -> Void)?
    var onAnswer: (() -> Void)?
    var onNotNow: (() -> Void)?
    private var isWaitingHovered = false
    var onNoticeAction: ((DictationNotice) -> Void)?
    var onTakeBack: (() -> Void)?
    /// The switches this person has. They show themselves only while the pointer rests on the block.
    @Published private(set) var switches: [SwitchMark] = []
    /// The pointer rests on the block, which then shows what the person left out of it.
    @Published private(set) var isPointedAt = false
    /// The one under the pointer.
    @Published var pointedSwitch: MainSwitch?
    /// At the foot of the screen the switches stand over the block, or it would move away.
    @Published var growsUp = false
    /// Who only passes on the way to another app gets nothing in the way.
    var rest = Duration.milliseconds(150)
    private var resting: Task<Void, Never>?
    /// Where they are, and where the whole block is, from the top left of the window.
    private var switchPlaces: [MainSwitch: CGRect] = [:]
    var blockPlace = CGRect.zero {
        didSet { if blockPlace != oldValue { onBlockMove?() } }
    }
    var onBlockMove: (() -> Void)?
    var onSwitchMark: ((MainSwitch) -> Void)?
    /// The pointer began or stopped resting on the listening window.
    var onPointedChange: ((Bool) -> Void)?
    /// The block started or stopped showing dictated words, or something to press.
    var onWordsShownChange: (() -> Void)?
    /// A new take in the same visible window can be on another display.
    var onNextTake: (() -> Void)?
    private var changesAtOnce = 0

    /// The window hears of a change when all of it is there. Halfway it would be made anew for a take
    /// that has begun, while it still holds what the last one said.
    private func atOnce(_ change: () -> Void) {
        let before = content, previousSwitch = pointedSwitch
        changesAtOnce += 1
        change()
        changesAtOnce -= 1
        let now = content
        guard changesAtOnce == 0,
              now.showsDictatedWords != before.showsDictatedWords || now.hasButtons != before.hasButtons
              || previousSwitch != pointedSwitch else { return }
        onWordsShownChange?()
    }

    func setWaitingHovered(_ hovered: Bool) {
        isWaitingHovered = hovered
        onWaitingHoverChange?(hovered)
    }

    /// A window that takes no clicks any more does not hear that the pointer went away.
    func pointerLeft() {
        if isWaitingHovered { setWaitingHovered(false) }
        rest(underPointer: false)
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
            teachesFinishKey: teachesFinishKey,
            waiting: waiting,
            asked: asked,
            answered: answered,
            outcome: outcome,
            livePreview: livePreview,
            alwaysShowsLivePreview: alwaysShowsLivePreview,
            liveWordsCover: liveWordsCover,
            key: key,
            isPaused: isRamblePaused,
            size: size,
            switches: switches,
            isPointedAt: isPointedAt
        )
    }

    func setLiveWordsConfiguration(alwaysShows: Bool, cover: LivePreviewCover?) {
        guard alwaysShowsLivePreview != alwaysShows || liveWordsCover != cover else { return }
        atOnce {
            alwaysShowsLivePreview = alwaysShows
            liveWordsCover = cover
        }
    }

    func showSwitches(_ marks: [SwitchMark]) {
        guard switches != marks else { return }
        switches = marks
        if marks.isEmpty { setPointed(false) }
    }

    /// The pointer came to the block, or left it.
    func setPointed(_ isThere: Bool) {
        guard isThere, state == .listening, notice == nil else {
            resting?.cancel()
            resting = nil
            let wasPointed = isPointedAt
            if wasPointed || pointedSwitch != nil {
                atOnce {
                    if isPointedAt { isPointedAt = false }
                    switchPlaces.removeAll()
                    if pointedSwitch != nil { pointedSwitch = nil }
                }
            } else {
                switchPlaces.removeAll()
            }
            if wasPointed { onPointedChange?(false) }
            return
        }
        guard !isPointedAt, resting == nil else { return }
        let rest = rest
        resting = Task { [weak self] in
            try? await Task.sleep(for: rest)
            guard let self, !Task.isCancelled else { return }
            resting = nil
            guard state == .listening, notice == nil, !isPointedAt else { return }
            atOnce { isPointedAt = true }
            onPointedChange?(true)
        }
    }

    func place(_ one: MainSwitch, at frame: CGRect) { switchPlaces[one] = frame }

    func contains(_ point: CGPoint) -> Bool {
        guard blockPlace.contains(point) else { return false }
        let glass: GlassShape = content.usesPanel ? .panel : .capsule
        return glass.outline.path(in: blockPlace).contains(point)
    }

    func switchMark(at point: CGPoint) -> MainSwitch? {
        guard isVisible, isPointedAt else { return nil }
        return content.switches.first { mark in
            guard let frame = switchPlaces[mark.one], frame.contains(point) else { return false }
            return Capsule(style: .circular).path(in: frame).contains(point)
        }?.one
    }

    /// What the panel draws, or `nil` while its window is off screen.
    ///
    /// AppKit ordering the panel out does not remove its retained SwiftUI tree.
    /// Keeping the visibility check here prevents an off-screen view from
    /// continuing a symbol effect, progress indicator, or glass composition.
    var visibleContent: OverlayContent? { isVisible ? content : nil }

    private let announcer: any AccessibilityAnnouncing
    /// A fixed time for every notice, so a test need not wait out the real ones (`NoticeTopic`).
    private let noticeDuration: Duration?
    private let titleDelay: Duration
    private var reveal: Task<Void, Never>?
    /// Marked `nonisolated(unsafe)` because the timer removes `deinit`, and it has
    /// isolated class - outside of isolation. They touch him only from the main
    /// stream: the panel lives entirely on it.
    nonisolated(unsafe) private var timer: Timer?
    private var startedAt: Date?
    /// Takes away what has been said for long enough.
    private var leaving: Task<Void, Never>?
    /// Whoever has the pointer on a button is about to press it.
    private var isUnderPointer = false
    private var sampleDuration = Duration.zero
    /// A fixed time for every outcome, so a test need not wait out the real ones.
    private let outcomeDuration: Duration?
    /// What only VoiceOver says, while the microphone is still open.
    private var unsaid: String?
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
        noticeDuration: Duration? = nil,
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
        leaving?.cancel()
        reveal?.cancel()
        resting?.cancel()
    }

    // MARK: One thing at a time

    /// The only way to change what the window says. What follows from it, its seconds, whether the
    /// window is there and what VoiceOver hears, is settled here once for everything.
    private func decide(_ change: (inout SmallWindowRule<Saying>) -> Void) {
        atOnce {
            let before = rule.said
            var next = rule
            change(&next)
            if next != rule { rule = next }
            let said = rule.said
            if said?.id != before?.id {
                isUnderPointer = false
                leave(said, after: said.flatMap { seconds(for: $0.saying) })
            }
            if notice != nil, isPointedAt { setPointed(false) }
            // The same words in a later impression are news again.
            if said == nil, before != nil || !rule.isShown { lastAnnouncement = nil }
            setVisible(rule.isShown)
            if isVisible { announceContent() }
        }
    }

    /// How long it stays, or `nil` where only an answer ends it.
    private func seconds(for saying: Saying) -> Duration? {
        switch saying {
        case .waiting, .question: nil
        case let .notice(notice): noticeDuration ?? notice.staysFor
        case let .outcome(outcome): outcomeDuration ?? outcome.topic.duration
        case .sample: sampleDuration
        }
    }

    private func leave(_ said: SmallWindowRule<Saying>.Said?, after duration: Duration?) {
        leaving?.cancel()
        leaving = nil
        guard let said, let duration else { return }
        leaving = Task { [weak self, id = said.id] in
            try? await Task.sleep(for: duration)
            // A cancelled sleep returns at once.
            guard !Task.isCancelled else { return }
            self?.decide { $0.end(id) }
        }
    }

    /// Its button was pressed, or there is nothing left to press.
    private func endWhatIsSaid() {
        guard let id = rule.said?.id else { return }
        decide { $0.end(id) }
    }

    /// Show the window for a moment as it will be. Only when it has nothing
    /// else to say: a dictation that runs shows its new size itself.
    func showSample(for duration: Duration = .seconds(2)) {
        guard isSample || !rule.isShown else { return }
        if !isSample { reeds.clear() }
        sampleDuration = duration
        decide { $0.say(.sample, .quiet) }
    }

    /// The application's words, also while the window says something else.
    private var heldWords: WaitingWords? { if case let .waiting(words) = rule.held { words } else { nil } }

    /// The words that wait, or `nil` once they no longer do.
    func setWaiting(_ words: WaitingWords?) {
        // Whoever tries the key in Ramble's own window sees the words there, and Home says the rest.
        let waiting = words.flatMap { $0.topic.place == .card ? $0 : nil }
        if let words, waiting == nil { say(words.accessibilityLabel(keyName: key.title, key: key.shortTitle)) }
        guard heldWords != waiting else { return }
        decide { rule in
            if let waiting { rule.hold(.waiting(waiting)) } else { rule.release() }
        }
    }

    func setQuestion(_ question: SpokenQuestion?, answered: SpokenQuestion?) {
        atOnce {
            if self.answered != answered { self.answered = answered }
            decide { rule in
                if let question {
                    if rule.held != .question(question) { rule.hold(.question(question)) }
                } else if case .question = rule.held {
                    rule.release()
                }
            }
        }
    }

    /// The real key went down or came up over something that it answers.
    func setKeyDown(_ down: Bool) {
        guard isKeyDown != down else { return }
        atOnce { isKeyDown = down }
        // A take that began under a question has its tone still to come.
        if isVisible { announceContent() }
    }

    /// Say how a waiting take ended, or what a click did, then leave.
    func showOutcome(_ outcome: TakeOutcome) {
        guard outcome.topic.duration != nil else { return say(outcome.message) }
        decide { $0.say(.outcome(outcome), outcome.topic.weight) }
    }

    /// Whoever has the pointer on "Undo" is about to press it. Once it is gone, "Undo" goes soon.
    func setTakeBackHovered(_ hovered: Bool) { rest(underPointer: hovered) }

    private func rest(underPointer isThere: Bool) {
        guard outcome == .unsure, isUnderPointer != isThere else { return }
        isUnderPointer = isThere
        leave(rule.said, after: isThere ? nil : outcomeDuration ?? .seconds(3))
    }

    func triggerTakeBack() {
        guard outcome == .unsure else { return }
        endWhatIsSaid()
        onTakeBack?()
    }

    func endTakeBack() {
        if outcome == .unsure { endWhatIsSaid() }
    }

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

    /// The take went hands-free, or stopped being so. Only this ends it: `hide()` can come late, when
    /// the next take is hands-free already.
    func setHandsFree(finishKey: String?, teaches: Bool = false) {
        guard handsFreeFinishKey != finishKey else { return }
        teachesFinishKey = teaches
        handsFreeFinishKey = finishKey
        guard finishKey != nil, state == .listening, notice == nil, isVisible else { return }
        announceContent()
    }

    /// Rolling words heard so far during a take.
    func setLivePreview(_ text: String?) {
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        guard livePreview != normalized else { return }
        if normalized != nil { expectsLiveWords = true }
        atOnce { livePreview = normalized }
    }

    func setRamblePaused(_ paused: Bool) {
        guard isRamblePaused != paused else { return }
        isRamblePaused = paused
        loudness = 0
        if state == .listening {
            setElapsed(elapsed, ticking: !paused)
        }
    }

    /// On a real resume, give the first cue if the microphone woke during the pause.
    /// The pause flag is also cleared on stop, when there is nothing to announce.
    func resumeRamble() {
        setRamblePaused(false)
        guard state == .listening, notice == nil, isVisible else { return }
        announceContent()
    }

    /// Show dictation status.
    func show(_ state: DictationState, elapsed: TimeInterval) {
        // Once text is recognized, the destination application is the only
        // useful feedback surface. Do not cover it with a redundant insertion HUD.
        guard state != .inserting, state != .idle else { return hide(whilePasting: state == .inserting) }
        let opens = (state == .preparing || state == .listening) && !isMicrophoneOpen
        let reusesWindow = opens && isVisible
        atOnce {
            // Words that came late belong to a take that is over.
            if self.state == .idle { livePreview = nil }
            // Opening a closed microphone starts a take, even while the last
            // take's notice is still up and its hiding never ran: the new take
            // gets its tone, and the same notice ending it is news again.
            if opens {
                lastAnnouncement = nil
                unsaid = nil
                hasCuedThisTake = false
                hasCuedHandsFree = false
                livePreview = nil
                expectsLiveWords = false
                // A new take grows from bare ground. At release the reeds lie
                // down and the clock freezes: that says the microphone has closed.
                reeds.clear()
                wind = ReedWind()
                heardAt = nil
            }
            if state != .listening {
                if state == .transcribing { expectsLiveWords = false }
                loudness = 0
                setPointed(false)
            }
            // A wait belongs to exactly one take. Leaving the flag set would let a
            // finished load narrate the next dictation.
            if state != .transcribing { isWaitingForEngine = false }
            if state != self.state { restartReveal(for: state) }
            self.state = state
            setElapsed(elapsed, ticking: state == .listening && !isRamblePaused)
            // What the last take left behind goes in the same moment.
            decide { state == .transcribing ? $0.write() : $0.begin() }
        }
        if reusesWindow { onNextTake?() }
    }

    /// Panel shortcut for VoiceOver.
    var accessibilityLabel: String { content.accessibilityLabel }

    func updateInputLevel(_ level: Float) {
        guard state == .listening, !isRamblePaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        loudness = wind.blow(peak: level, for: now - (heardAt ?? now))
        heardAt = now
    }

    /// Show the message for its seconds, where it matters enough. Whether it is shown at all, its topic
    /// decides: words that wait stand on a card (`setWaiting`), and much only VoiceOver says.
    /// - Parameter ofThisTake: What became of the take in the window. Anything else waits until
    ///   nobody speaks, or is not said.
    func showNotice(_ notice: DictationNotice, ofThisTake: Bool = false) {
        if notice.isOfEarlierTake {
            // It covers nothing here, and comes once nobody speaks. The words that stand there then are of
            // another dictation, so it says which one it was.
            guard notice.topic.outlastsTheNextTake else { return }
            var earlier = notice
            earlier.isOfEarlierTake = false
            if notice.topic != .clipboardIsLost {
                earlier.message = L10n.mac("The dictation before: %@", notice.message)
            }
            return decide { $0.owe(.notice(earlier), isPermanent: notice.topic.isPermanentLoss) }
        }
        if notice.topic.place == .aloud { return say(notice.message) }
        decide { $0.say(.notice(notice), notice.weight, ofThisTake: ofThisTake) }
    }

    /// Runs the button on the active notice card, which is over with it.
    func triggerNoticeAction() {
        guard let notice, notice.hasButton else { return }
        endWhatIsSaid()
        onNoticeAction?(notice)
    }

    func endLouderOffer() {
        if notice?.offersLouderMicrophone == true { endWhatIsSaid() }
    }

    /// Progress is over. While pasting, keep earlier messages waiting for the outcome.
    func hide(whilePasting: Bool = false) {
        atOnce {
            setElapsed(elapsed, ticking: false)
            // Commit the finished state before the visibility callback enters
            // AppKit. A hidden hosting view must not keep describing live work.
            state = .idle
            loudness = 0
            isWaitingForEngine = false
            restartReveal(for: .idle)
            // The next dictation gets its tone again.
            hasCuedThisTake = false
            hasCuedHandsFree = false
            // The next block comes up under a pointer that only lies there.
            setPointed(false)
            isRamblePaused = false
            livePreview = nil
            expectsLiveWords = false
            decide { rule in
                if whilePasting { rule.insert() } else { rule.finish() }
            }
        }
        sayWhatWaits()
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

    /// What whoever sees the screen knows already.
    private func say(_ words: String) {
        unsaid = words.isEmpty ? nil : words
        sayWhatWaits()
    }

    private func sayWhatWaits() {
        guard !isMicrophoneOpen, let words = unsaid else { return }
        unsaid = nil
        announcer.announce(words, urgent: false)
    }

    private var isMicrophoneOpen: Bool { state == .preparing || state == .listening }
}

/// Where the block stands in its window. The window keeps its size for a whole dictation: a window
/// changes at once, and in one that stands still the block can grow and shrink as it likes.
struct OverlayStage: View {
    /// Enough for the widest line, the newest words and both switches.
    static let room = CGSize(width: OverlayContent.switchWidth, height: 352)

    @ObservedObject var model: OverlayModel

    var body: some View {
        let isTake = model.content.isTake
        OverlayView(model: model)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.blockPlace = $0 }
            .frame(
                width: isTake ? Self.room.width : nil, height: isTake ? Self.room.height : nil,
                alignment: model.growsUp ? .bottom : .top
            )
            .padding(FloatingPanel.margin)
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    /// What the person chose, or `nil` as long as they haven't: words that wait are covered at first.
    @State private var choseToReveal: Bool?
    @State private var showsAllWaitingWords = false
    @Environment(\.accessibilityReduceMotion) private var still

    /// The buttons of a card.
    private static let button: CGFloat = 32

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

    /// One piece of glass. One line is a capsule; what comes under it makes it a pane.
    private func block(_ content: OverlayContent) -> some View {
        let width = content.panelWidth.map { CGFloat($0) }
        return inside(content)
            .frame(
                // "Undo" alone needs no more room than its button.
                minWidth: width ?? (content.outcome == .unsure ? 0 : content.size.leastWidth),
                maxWidth: width ?? Bauspiel.Size.capsuleMaxWidth,
                // A short line stands in the middle of the narrowest capsule.
                alignment: content.isTake || !content.usesPanel ? .center : .leading
            )
            .fixedSize(horizontal: width == nil, vertical: true)
            .glassBlock(content.usesPanel ? .panel : .capsule)
            .onChange(of: content.showsKeyCap ? model.key : nil, initial: true) { _, key in
                if let key { model.onFinishKeyShown?(key) }
            }
            .animation(still ? nil : Bauspiel.Motion.move, value: outline(of: content))
            .accessibilityElement(children: content.hasButtons ? .contain : .ignore)
            .accessibilityLabel(model.accessibilityLabel)
            .modifier(ListeningControls(
                rows: content.switches,
                label: content.accessibilityLabel,
                words: content.livePreview,
                cover: content.liveWordsCover?.explanation()
            ) { model.onSwitchMark?($0) })
            // The window changes its size at once between a take and a card, so nothing glides there.
            .id(content.isTake)
    }

    /// What gives the block of a take another size. It glides there; everything else stands at once.
    private func outline(of content: OverlayContent) -> [AnyHashable] {
        guard content.isTake else { return [] }
        return [
            content.size, model.isPointedAt, content.isPaused, content.showsKeyCap, content.elapsedTimer != nil,
            content.livePreview != nil, content.liveWordsCover != nil,
        ]
    }

    @ViewBuilder
    private func inside(_ content: OverlayContent) -> some View {
        if let waiting = content.waiting {
            waitingWords(waiting)
        } else if content.isAsked, let question = content.question {
            asked(question)
        } else if !content.isTake {
            line(content)
        } else if let question = content.question {
            VStack(alignment: .leading, spacing: 4) {
                whatIsAsked(question)
                    // The window of a take keeps its height.
                    .lineLimit(3)
                    .padding([.horizontal, .top], 16)
                take(content)
            }
            .padding(.bottom, 8)
        } else {
            take(content)
        }
    }

    // MARK: A question

    private func whatIsAsked(_ question: SpokenQuestion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            aside(L10n.mac("%@ asks:", question.name))
            sentence(question.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func asked(_ question: SpokenQuestion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            whatIsAsked(question).accessibilityElement(children: .combine)
            HStack(spacing: 4) {
                Button {
                    model.onAnswer?()
                } label: {
                    HStack(spacing: 8) {
                        KeyCap(title: model.key.shortTitle, isPressed: model.isKeyDown, onInk: true)
                        Text(L10n.mac("Answer"))
                    }
                }
                .buttonStyle(.pill(.ink, height: Self.button))
                .accessibilityLabel(L10n.mac("Answer"))
                Button(L10n.tr("Not now")) { model.onNotNow?() }
                    .buttonStyle(.pill(.quiet, height: Self.button))
            }
        }
        .padding(16)
    }

    // MARK: A take

    @ViewBuilder
    private func take(_ content: OverlayContent) -> some View {
        if content.size.saysWhatHappens {
            takeInWords(content).transition(.opacity)
        } else {
            takeInReeds(content).transition(.opacity)
        }
    }

    private func takeInWords(_ content: OverlayContent) -> some View {
        let switches = content.showsSwitches ? content.switches : []
        // The rows stay next to the anchored line. Words arriving or becoming
        // private can only move the far edge, never a target under the pointer.
        return VStack(spacing: 0) {
            let above = model.growsUp && !switches.isEmpty
            if above {
                preview(content)
                named(switches)
            }
            TakeLine(
                content: content, key: model.key.shortTitle, isKeyDown: model.isKeyDown, motion: model.reeds
            ) { [model] in model.loudness }
            if !above {
                named(switches)
                preview(content)
            }
        }
    }

    @ViewBuilder
    private func preview(_ content: OverlayContent) -> some View {
        let keepsSpace = content.showsSwitches && model.expectsLiveWords
        let edge: Edge.Set = model.growsUp && content.showsSwitches ? .top : .bottom
        if let cover = content.liveWordsCover {
            aside(cover.explanation())
                .frame(
                    maxWidth: .infinity,
                    minHeight: keepsSpace ? 2 * Bauspiel.Typography.wordsSmall.lineHeight : nil,
                    alignment: .leading
                )
                .padding(.horizontal, 16)
                .padding(edge, 12)
        } else if keepsSpace || content.livePreview != nil {
            NewestWords(words: content.livePreview ?? "", margin: 16)
                .frame(height: keepsSpace ? 2 * Bauspiel.Typography.wordsSmall.lineHeight : nil)
                .padding(edge, 12)
        }
    }

    @ViewBuilder
    private func named(_ switches: [SwitchMark]) -> some View {
        if !switches.isEmpty {
            NamedSwitches(switches: switches, pointed: model.pointedSwitch) { model.place($0, at: $1) }
                .padding(model.growsUp ? .top : .bottom, NamedSwitches.inset)
                .transition(.opacity)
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
                    KeyHint(sentence: L10n.mac("%@ to finish"), key: model.key.shortTitle, isPressed: model.isKeyDown)
                        .padding(.trailing, 12)
                }
                if let resumeKey = content.resumeKey {
                    KeyHint(sentence: L10n.mac("%@ to go on"), key: resumeKey).padding(.trailing, 12)
                }
            }
            // As high as a line of the words, so that it stands on the first.
            .frame(minHeight: preview.isEmpty ? content.size.height : Bauspiel.Size.keyCap)
            if !preview.isEmpty {
                NewestWords(words: preview, margin: 12)
            }
        }
        .padding(.vertical, preview.isEmpty ? 0 : 8)
        // Beside words also the tiny field keeps the margin of the small one:
        // the edge that is close to it alone is a panel's edge now.
        .padding(.leading, preview.isEmpty ? 0 : DictationOverlaySize.small.reeds.sides - content.size.reeds.sides)
    }

    /// The grass while Ramble listens, because there it shows the voice. While it writes three
    /// calm dots, and in a pause the two bars that everybody knows.
    private func sign(_ content: OverlayContent) -> some View {
        let field = content.size.reeds, isTiny = content.size == .tiny
        return ZStack {
            switch content.reeds {
            case .listening:
                GrassSign(
                    motion: model.reeds, field: field,
                    ink: content.hearsYou ? Bauspiel.Palette.live : Bauspiel.Palette.ink
                ) { [model] in model.loudness }
                    .transition(.opacity)
            case .writing: WritingDots(dot: isTiny ? 4 : 6).transition(.opacity)
            case .paused: PauseBars(height: isTiny ? 9 : 14).transition(.opacity)
            case .resting: EmptyView()
            }
        }
        .frame(width: field.width, height: field.size.height)
        .animation(.easeOut(duration: Bauspiel.Motion.Seconds.crossFade), value: content.reeds)
        .accessibilityHidden(true)
    }

    // MARK: A notice, or how waiting ended

    /// What happened, in one sentence. A few words alone are set larger, beside their sign.
    @ViewBuilder
    private func line(_ content: OverlayContent) -> some View {
        let words = content.title ?? ""
        if content.outcome == .unsure {
            Button(L10n.mac("Undo")) { model.triggerTakeBack() }
                .buttonStyle(.pill(.quiet, height: Self.button))
                .padding(6)
                .onHover { model.setTakeBackHovered($0) }
        } else if case let .switched(mark, hint) = content.outcome {
            HStack(spacing: 12) {
                SwitchFace(isOn: mark.isOn, size: SwitchFace.small)
                VStack(alignment: .leading, spacing: 2) {
                    sentence(words)
                    if let hint { aside(hint) }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 18)
            .padding(.vertical, hint == nil ? 0 : 12)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
        } else if case let .answered(_, said) = content.outcome {
            VStack(alignment: .leading, spacing: 2) {
                sentence(words)
                if !said.isEmpty { aside(said).lineLimit(2) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        } else if let action = content.noticeActionTitle {
            VStack(alignment: .leading, spacing: 12) {
                sentence(words)
                Button(action) { model.triggerNoticeAction() }
                    .buttonStyle(.pill(.ink, height: Self.button))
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
                } else {
                    sentence(words)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, content.titleIsLabel ? 0 : 12)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
        }
    }

    private func sentence(_ words: String) -> some View {
        Text(words)
            .bauspiel(Bauspiel.Typography.body)
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Under a sentence, for who wants to know more.
    private func aside(_ words: String) -> some View {
        Text(words)
            .bauspiel(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Words that wait

    @ViewBuilder
    private func waitingWords(_ waiting: WaitingWords) -> some View {
        if waiting.isCopied { copiedWords(waiting) } else { uncopiedWaitingWords(waiting) }
    }

    private var done: some View { SignView(sign: .done, size: 18, ink: Bauspiel.Palette.ink) }

    private func closesCopied(_ waiting: WaitingWords) -> some View {
        Button {
            model.onWaitingLater?()
        } label: {
            ToolIcon(symbol: "xmark", size: Bauspiel.Size.icon)
        }
        .buttonStyle(.pill(.quiet, height: Self.button, round: true))
        .help(L10n.tr("Dismiss"))
        .accessibilityLabel(L10n.tr("Dismiss"))
        .accessibilityHint(waiting.isKeptNowhereElse ? "" : L10n.mac("Keeps the words on your clipboard and in Ramble"))
    }

    /// The sentence names the key that pastes, so the card needs no button for it. The words stay
    /// hidden until the eye is pressed.
    private func copiedWords(_ waiting: WaitingWords) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                // Nobody knows whether they arrived, so nothing says that all is well.
                if waiting.topic == .copied { done.padding(.trailing, 6) }
                sentence(waiting.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                coverButton(waiting)
                closesCopied(waiting)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 10)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)

            if reveals || waiting.note != nil {
                waitingPreview(waiting)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
        }
        .onHover { model.setWaitingHovered($0) }
    }

    /// Revealed text is capped at four lines with "Show all", keeping the action reachable.
    /// VoiceOver reads the text only once revealed.
    private func waitingPreview(_ waiting: WaitingWords) -> some View {
        let words = Text(waiting.words)
            .bauspiel(Bauspiel.Typography.wordsSmall)
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(L10n.tr("Your words"))
            .accessibilityValue(waiting.words)

        return VStack(alignment: .leading, spacing: 8) {
            if reveals {
                if showsAllWaitingWords {
                    ScrollView { words }
                        .frame(maxHeight: 180)
                } else {
                    WaitingExcerpt(words: words) {
                        Button(L10n.tr("Show all")) {
                            showsAllWaitingWords = true
                        }
                        .buttonStyle(.pill(.quiet, height: Self.button))
                        // Its word starts where the words above it start.
                        .padding(.leading, -16)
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

    /// What happened, the text where the person cannot know it, and the one thing to do, with its key.
    private func uncopiedWaitingWords(_ waiting: WaitingWords) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonLine(waiting)

            if reveals || waiting.note != nil {
                waitingPreview(waiting)
            }

            HStack(spacing: 4) {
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
                .buttonStyle(.pill(.ink, height: Self.button))
                .accessibilityLabel(waiting.actionVerb)
                if waiting.canKeepForLater {
                    Button(L10n.tr("Not now")) { model.onWaitingLater?() }
                        .buttonStyle(.pill(.quiet, height: Self.button))
                        .accessibilityHint(L10n.mac("Keeps the words in Ramble"))
                }
                Spacer(minLength: 0)
                coverButton(waiting)
            }
        }
        .padding(16)
        .onHover { hovering in
            if waiting.leavesByItself { model.setWaitingHovered(hovering) }
        }
    }

    private var reveals: Bool { choseToReveal ?? false }

    /// Shows the words that were said, and hides them again.
    private func coverButton(_ waiting: WaitingWords) -> some View {
        let isShown = reveals
        let name = isShown ? L10n.tr("Hide") : L10n.tr("Show")
        return Button {
            choseToReveal = !isShown
            showsAllWaitingWords = false
        } label: {
            ToolIcon(symbol: isShown ? "eye.slash" : "eye", size: Bauspiel.Size.icon)
        }
        .buttonStyle(.pill(.quiet, height: Self.button, round: true))
        .help(name)
        .accessibilityLabel(name)
    }

    private func reasonLine(_ waiting: WaitingWords) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StateGlyphView(glyph: waiting.glyph, size: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            sentence(waiting.headline)
        }
        .accessibilityElement(children: .combine)
    }
}

/// At the same width, a fifth line adds height only when four lines leave words out.
struct WaitingExcerpt<Words: View, More: View>: View {
    let words: Words
    @ViewBuilder let more: () -> More
    @State private var four: CGFloat = 0
    @State private var five: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            words.lineLimit(4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { four = $0 }
                .background {
                    words.lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { five = $0 }
                }
            if four > 0, five > four + 1 { more() }
        }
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
                .foregroundStyle(Bauspiel.Palette.ink3)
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
