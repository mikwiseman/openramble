import AppKit
import Carbon.HIToolbox
import DictationCore
import Foundation

/// Active-only CGEventTap installed ONLY while hands-free dictation is live, so
/// pressing Spacebar pauses/resumes without inserting a stray space character into
/// the user's focused document. Torn down immediately when hands-free ends.
///
/// Which Space that is and which one somebody types, `PauseKey` decides. Of all other keys
/// only their moment counts, and whether they write anything. None is kept.
@MainActor
public protocol SpacebarPauseIntercepting: AnyObject {
    var onSpacebar: (() -> Bool)? { get set }
    func setActive(_ active: Bool)
}

@MainActor
public final class NoOpSpacebarPauseInterceptor: SpacebarPauseIntercepting {
    public var onSpacebar: (() -> Bool)?
    public init() {}
    public func setActive(_ active: Bool) {}
}

@MainActor
public final class SystemSpacebarPauseInterceptor: SpacebarPauseIntercepting {
    public var onSpacebar: (() -> Bool)?
    private var pauseKey = PauseKey()
    /// When the last Space was taken, and from which program.
    private var taken: (at: TimeInterval, app: pid_t?)?
    /// Keys that this app presses are nobody's typing, like the ⌘V that brings the words of the
    /// take before. A test presses them itself.
    var minds: (_ press: PressedKey) -> Bool = { !$0.isOurs }
    /// The program in front, and how long ago somebody clicked: a click can have put the cursor
    /// into another window.
    var front: () -> (app: pid_t?, sinceClick: TimeInterval) = {
        (NSWorkspace.shared.frontmostApplication?.processIdentifier,
         SystemSpacebarPauseInterceptor.sinceClick {
             CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
         })
    }

    /// The right button moves the cursor as well, and so does a third one.
    nonisolated static func sinceClick(_ seconds: (CGEventType) -> TimeInterval) -> TimeInterval {
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].map(seconds).min() ?? .infinity
    }

    nonisolated(unsafe) private var eventTap: CFMachPort?
    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?

    public init() {}

    deinit {
        stop()
    }

    public func setActive(_ active: Bool) {
        if active {
            startIfNeeded()
        } else {
            stop()
        }
    }

    private func startIfNeeded() {
        guard eventTap == nil, AXIsProcessTrusted() else { return }
        (pauseKey, taken) = (PauseKey(), nil)
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let ref = Unmanaged.passUnretained(self)
        let callback: CGEventTapCallBack = { proxy, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<SystemSpacebarPauseInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated {
                    interceptor.missedKeys()
                    if let tap = interceptor.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            let press = PressedKey(event)
            switch MainActor.assumeIsolated({ interceptor.hears(press) }) {
            case .passes: break
            case .isTaken: return nil
            case let .passesBehind(spaces):
                // macOS puts what an event tap posts in front of the event that it hands on,
                // however fast somebody types (`CGEventTapPostEvent`).
                for index in 0..<spaces * 2 {
                    let space = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: index.isMultiple(of: 2))
                    space?.flags = []
                    space?.tapPostEvent(proxy)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: ref.toOpaque()
        ) else {
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
    }

    /// macOS switched the listener off for a while. Nobody knows what was typed meanwhile, or where, so
    /// a Space from before is not put in front of the next letter.
    func missedKeys() { taken = nil }

    /// What becomes of a key while a hands-free dictation runs.
    func hears(_ press: PressedKey, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PauseKey.Verdict {
        guard minds(press) else { return .passes }
        let space = taken
        var key = pauseKey
        // The keys have their own clock. The age of a click is measured now.
        let at = press.pressedAt ?? now
        let verdict = key.hears(press.key, at: at, isInTheSamePlace: {
            let front = front()
            return space.map { front.app == $0.app && front.sinceClick > now - $0.at } ?? false
        }, toggle: { onSpacebar?() ?? false })
        pauseKey = key
        switch verdict {
        case .passes, .passesBehind: taken = nil
        case .isTaken where press.key == .space(isRepeat: true): break
        case .isTaken: taken = (at, front().app)
        }
        return verdict
    }

    nonisolated public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }
}

/// What a hands-free dictation has to know of a key: whether it is Space, and whether it writes
/// anything. Never what.
struct PressedKey: Sendable, Equatable {
    var key: PauseKey.Key
    var isOurs = false
    var pressedAt: TimeInterval?

    init(_ key: PauseKey.Key) { self.key = key }

    init(_ event: CGEvent) {
        if event.timestamp != 0 { pressedAt = TimeInterval(event.timestamp) / 1_000_000_000 }
        isOurs = event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
        let held = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if code == Int64(kVK_Space) {
            // ⌥Space opens many a program and ⇧Space scrolls up, right after a pause, too.
            key = held.isEmpty ? .space(isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0) : .other
            return
        }
        // The two input switches beside Space on a Japanese keyboard can have
        // no character, just like an accent that waits for its letter.
        guard code != Int64(kVK_JIS_Eisu), code != Int64(kVK_JIS_Kana),
              held.isDisjoint(with: [.maskCommand, .maskControl]) else {
            key = .other
            return
        }
        var length = 0, unit: UniChar = 0
        event.keyboardGetUnicodeString(maxStringLength: 1, actualStringLength: &length, unicodeString: &unit)
        // An accent that waits for its letter has no sign yet. Arrows and the F keys have one that
        // nobody can write.
        let writes = length == 0 || unit >= 0x20 && unit != 0x7F && !(0xF700...0xF8FF).contains(unit)
        key = writes ? .writes : .other
    }
}
