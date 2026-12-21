import AppKit
import DictationCore
import Foundation

/// Owns `HardwareTriggerPolicy` for mouse side buttons (Buttons 3/4/5),
/// HID foot pedals, Bluetooth clickers, and dual-action dictation triggers.
///
/// Primary mouse clicks (buttons 0, 1, 2) are strictly ignored.
@MainActor
public final class HardwareTriggerController: ObservableObject {
    public static let bindingsKey = "hardwareTriggerBindings"

    @Published public private(set) var policy: HardwareTriggerPolicy

    public var onCommand: ((HardwareTriggerCommand) -> Void)?
    public var isRecordingProvider: () -> Bool = { false }

    private let defaults: UserDefaults
    nonisolated(unsafe) private var globalMouseMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    nonisolated(unsafe) private var globalKeyMonitor: Any?
    nonisolated(unsafe) private var localKeyMonitor: Any?

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.bindingsKey),
           let decoded = try? JSONDecoder().decode([HardwareTriggerBinding].self, from: data) {
            self.policy = HardwareTriggerPolicy(bindings: decoded)
        } else {
            self.policy = HardwareTriggerPolicy(bindings: [])
        }
    }

    deinit {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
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

    public var isFootPedalEnabled: Bool {
        policy.bindings.contains { binding in
            if case .hidFootPedal = binding.source { return binding.isEnabled }
            return false
        }
    }

    public var isBluetoothClickerEnabled: Bool {
        policy.bindings.contains { binding in
            if case .bluetoothClicker = binding.source { return binding.isEnabled }
            return false
        }
    }

    public func setMouseSideButtonsEnabled(_ enabled: Bool, verbatimButton: Int = 4, shapeButton: Int = 5) {
        policy.bindings.removeAll {
            if case .mouseSideButton = $0.source { return true }
            return false
        }
        if enabled {
            policy.bindings.append(
                contentsOf: HardwareTriggerPolicy.mouseSideButtonDefaults(
                    verbatimButton: verbatimButton,
                    shapeButton: shapeButton
                )
            )
        }
        persist()
        reconcileMonitors()
    }

    public func setFootPedalEnabled(_ enabled: Bool, gesture: TriggerGesture = .holdToTalk) {
        policy.bindings.removeAll {
            if case .hidFootPedal = $0.source { return true }
            return false
        }
        if enabled {
            var binding = HardwareTriggerPolicy.footPedalDefault()
            binding.gesture = gesture
            policy.bindings.append(binding)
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

    public func resetState() {
        policy.reset()
    }

    /// Starts passive NSEvent observers ONLY when at least one mouse or clicker binding is enabled
    /// and Accessibility is granted. Safe to skip in headless tests.
    public func startMonitoringIfNeeded(accessibilityTrusted: Bool) {
        guard accessibilityTrusted else {
            stopMonitoring()
            return
        }
        reconcileMonitors()
    }

    public func stopMonitoring() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        globalKeyMonitor = nil
        localKeyMonitor = nil
    }

    private func reconcileMonitors() {
        guard AXIsProcessTrusted() else { return }

        if isMouseSideButtonsEnabled {
            if globalMouseMonitor == nil {
                globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
                    MainActor.assumeIsolated { self?.handleMouseEvent(event) }
                }
            }
            if localMouseMonitor == nil {
                localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
                    self?.handleMouseEvent(event)
                    return event
                }
            }
        } else {
            if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
            if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
            globalMouseMonitor = nil
            localMouseMonitor = nil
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

    private func handleMouseEvent(_ event: NSEvent) {
        let buttonNumber = event.buttonNumber
        guard HardwareTriggerPolicy.isSupportedMouseSideButton(buttonNumber) else { return }
        let source = HardwareTriggerSource.mouseSideButton(buttonNumber: buttonNumber)
        let triggerEvent: HardwareTriggerEvent = event.type == .otherMouseDown
            ? .down(source: source, timestamp: event.timestamp)
            : .up(source: source, timestamp: event.timestamp)
        _ = process(triggerEvent, isRecording: isRecordingProvider())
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
