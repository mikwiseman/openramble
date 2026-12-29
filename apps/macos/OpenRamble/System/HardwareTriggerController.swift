import AppKit
import DictationCore
import Foundation

/// Owns `HardwareTriggerPolicy` for mouse side buttons (Back and Forward) and
/// Bluetooth clickers.
///
/// Primary mouse clicks (buttons 0, 1, 2) are strictly ignored.
@MainActor
public final class HardwareTriggerController: ObservableObject {
    public static let bindingsKey = "hardwareTriggerBindings"

    @Published public private(set) var policy: HardwareTriggerPolicy

    public var onCommand: ((HardwareTriggerCommand) -> Void)?
    public var isRecordingProvider: () -> Bool = { false }

    private let defaults: UserDefaults
    private let isTrusted: () -> Bool
    nonisolated(unsafe) private var mouseTap: CFMachPort?
    nonisolated(unsafe) private var mouseTapSource: CFRunLoopSource?
    nonisolated(unsafe) private var globalKeyMonitor: Any?
    nonisolated(unsafe) private var localKeyMonitor: Any?

    public init(defaults: UserDefaults, isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.defaults = defaults
        self.isTrusted = isTrusted
        if let data = defaults.data(forKey: Self.bindingsKey),
           let decoded = try? JSONDecoder().decode([HardwareTriggerBinding].self, from: data) {
            self.policy = HardwareTriggerPolicy(bindings: Self.current(decoded))
        } else {
            self.policy = HardwareTriggerPolicy(bindings: [])
        }
    }

    /// What an earlier version saved, as it reads now. 0.64 saved the side
    /// buttons one number too high, and a foot pedal nothing listened to. The
    /// only choice there ever was for the buttons is on or off, so on means
    /// Back and Forward.
    private static func current(_ saved: [HardwareTriggerBinding]) -> [HardwareTriggerBinding] {
        var mouseIsOn = false
        var result = saved.filter { binding in
            switch binding.source {
            case .mouseSideButton:
                mouseIsOn = mouseIsOn || binding.isEnabled
                return false
            case .hidFootPedal:
                return false
            case .bluetoothClicker, .keyboardShortcut:
                return true
            }
        }
        if mouseIsOn { result += HardwareTriggerPolicy.mouseSideButtonDefaults() }
        return result
    }

    deinit {
        stopMouseTap()
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    }

    // MARK: - Feature toggles

    public var isMouseSideButtonsEnabled: Bool {
        policy.bindings.contains { binding in
            if case .mouseSideButton = binding.source { return binding.isEnabled }
            return false
        }
    }

    public var isBluetoothClickerEnabled: Bool {
        policy.bindings.contains { binding in
            if case .bluetoothClicker = binding.source { return binding.isEnabled }
            return false
        }
    }

    public func setMouseSideButtonsEnabled(_ enabled: Bool) {
        policy.bindings.removeAll {
            if case .mouseSideButton = $0.source { return true }
            return false
        }
        if enabled {
            policy.bindings.append(contentsOf: HardwareTriggerPolicy.mouseSideButtonDefaults())
        }
        persist()
        reconcileMonitors()
    }

    public func setBluetoothClickerEnabled(_ enabled: Bool, keyCode: UInt16 = 0x74) {
        policy.bindings.removeAll {
            if case .bluetoothClicker = $0.source { return true }
            return false
        }
        if enabled {
            policy.bindings.append(HardwareTriggerPolicy.bluetoothClickerDefault(keyCode: keyCode))
        }
        persist()
        reconcileMonitors()
    }

    // MARK: - Event handling

    @discardableResult
    public func process(_ event: HardwareTriggerEvent, isRecording: Bool) -> HardwareTriggerCommand {
        let command = policy.handle(event, isCurrentlyRecording: isRecording)
        if command != .ignore {
            onCommand?(command)
        }
        return command
    }

    /// Starts listening ONLY when at least one mouse or clicker binding is enabled
    /// and Accessibility is granted. Safe to skip in headless tests.
    public func startMonitoringIfNeeded(accessibilityTrusted: Bool) {
        guard accessibilityTrusted else {
            stopMonitoring()
            return
        }
        reconcileMonitors()
    }

    public func stopMonitoring() {
        stopMouseTap()
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        globalKeyMonitor = nil
        localKeyMonitor = nil
        // A button released after a lock must not stop a new take.
        let reset = HardwareTriggerPolicy(bindings: policy.bindings, doubleTapWindowSeconds: policy.doubleTapWindowSeconds)
        if policy != reset { policy = reset }
    }

    private func reconcileMonitors() {
        // Every permission poll comes through here on the main thread, so the
        // system is asked only when there is something to start or to stop.
        guard isMouseSideButtonsEnabled != (mouseTap != nil)
            || isBluetoothClickerEnabled != (globalKeyMonitor != nil) else { return }
        guard isTrusted() else { return }

        if isMouseSideButtonsEnabled {
            startMouseTapIfNeeded()
        } else {
            stopMouseTap()
        }

        if isBluetoothClickerEnabled {
            if globalKeyMonitor == nil {
                globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                    MainActor.assumeIsolated { self?.handleClickerKeyEvent(event) }
                }
            }
            if localKeyMonitor == nil {
                localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                    self?.handleClickerKeyEvent(event)
                    return event
                }
            }
        } else {
            if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
            if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
            globalKeyMonitor = nil
            localKeyMonitor = nil
        }
    }

    /// A tap and not an observer, because the press has to stop here: a browser
    /// takes the same Back for itself, and would leave the page being
    /// dictated into. It sees the side buttons only, never a click.
    private func startMouseTapIfNeeded() {
        guard mouseTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.otherMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<HardwareTriggerController>.fromOpaque(userInfo).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated {
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = controller.mouseTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return false
                }
                return controller.handleMouseEvent(event)
            }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        mouseTap = tap
        mouseTapSource = source
    }

    nonisolated private func stopMouseTap() {
        if let mouseTap {
            CGEvent.tapEnable(tap: mouseTap, enable: false)
            CFMachPortInvalidate(mouseTap)
        }
        if let mouseTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), mouseTapSource, .commonModes)
        }
        mouseTap = nil
        mouseTapSource = nil
    }

    /// Returns whether the press was ours, and so goes no further.
    func handleMouseEvent(_ event: CGEvent) -> Bool {
        guard event.type == .otherMouseDown || event.type == .otherMouseUp else { return false }
        let buttonNumber = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        guard isMouseSideButtonsEnabled,
              HardwareTriggerPolicy.isSupportedMouseSideButton(buttonNumber) else { return false }
        let source = HardwareTriggerSource.mouseSideButton(buttonNumber: buttonNumber)
        let timestamp = ProcessInfo.processInfo.systemUptime
        _ = process(
            event.type == .otherMouseDown
                ? .down(source: source, timestamp: timestamp)
                : .up(source: source, timestamp: timestamp),
            isRecording: isRecordingProvider()
        )
        return true
    }

    func handleClickerKeyEvent(_ event: NSEvent) {
        let isKeyDown = event.type == .keyDown
        let isRepeat = isKeyDown ? event.isARepeat : false
        guard Self.shouldAcceptClickerKeyEvent(
            isKeyDown: isKeyDown,
            isARepeat: isRepeat,
            modifierFlags: event.modifierFlags
        ) else { return }
        let source = HardwareTriggerSource.bluetoothClicker(keyCode: event.keyCode)
        let triggerEvent: HardwareTriggerEvent = isKeyDown
            ? .down(source: source, timestamp: event.timestamp)
            : .up(source: source, timestamp: event.timestamp)
        _ = process(triggerEvent, isRecording: isRecordingProvider())
    }

    static func shouldAcceptClickerKeyEvent(
        isKeyDown: Bool,
        isARepeat: Bool,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        if isKeyDown && isARepeat { return false }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        if !modifierFlags.intersection(disallowedModifiers).isEmpty { return false }
        return true
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(policy.bindings) {
            defaults.set(data, forKey: Self.bindingsKey)
        }
    }
}
