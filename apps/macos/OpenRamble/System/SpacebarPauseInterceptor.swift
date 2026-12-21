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

@MainActor
public final class SystemSpacebarPauseInterceptor: SpacebarPauseIntercepting {
    public var onSpacebar: (() -> Bool)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retainedSelf: Unmanaged<SystemSpacebarPauseInterceptor>?

    public init() {}

    deinit {
        // Teardown happens via setActive(false) on MainActor before deallocation.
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
        let ref = Unmanaged.passRetained(self)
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
            let consumed = MainActor.assumeIsolated {
                interceptor.onSpacebar?() ?? false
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
            ref.release()
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        self.retainedSelf = ref
    }

    private func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        retainedSelf?.release()
        retainedSelf = nil
    }
}
