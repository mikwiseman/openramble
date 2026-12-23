import AppKit
import Carbon.HIToolbox
import Foundation

/// Active-only CGEventTap installed ONLY while hands-free dictation is live, so
/// pressing Spacebar pauses/resumes without inserting a stray space character into
/// the user's focused document. Torn down immediately when hands-free ends.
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

/// One press of Space is one answer, however long the key stays down: its
/// repeats would pause and go on many times a second.
struct HeldSpacebar {
    private var wasTaken = false

    /// Whether the event belongs to the pause and stays out of the document.
    mutating func takes(isRepeat: Bool, ask: () -> Bool) -> Bool {
        if !isRepeat { wasTaken = ask() }
        return wasTaken
    }
}

@MainActor
public final class SystemSpacebarPauseInterceptor: SpacebarPauseIntercepting {
    public var onSpacebar: (() -> Bool)?
    private var space = HeldSpacebar()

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
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let ref = Unmanaged.passUnretained(self)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<SystemSpacebarPauseInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated {
                    if let tap = interceptor.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            guard keyCode == UInt16(kVK_Space) else { return Unmanaged.passUnretained(event) }
            let flags = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            guard flags.isEmpty else { return Unmanaged.passUnretained(event) }
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let consumed = MainActor.assumeIsolated {
                interceptor.space.takes(isRepeat: isRepeat) { interceptor.onSpacebar?() ?? false }
            }
            return consumed ? nil : Unmanaged.passUnretained(event)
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
