import Foundation

/// Whether a dictation trigger requests direct Clean Verbatim insertion or
/// enters Shape / Command mode.
public enum DictationActionMode: String, Codable, Sendable, Equatable, CaseIterable {
    case cleanVerbatim
    case shapeOrCommand
}

/// Physical input source capable of triggering dictation without touching the
/// primary keyboard shortcut.
public enum HardwareTriggerSource: Codable, Sendable, Equatable, Hashable {
    /// Mouse side buttons (Buttons 3, 4, 5). Primary buttons 0/1/2 are rejected.
    case mouseSideButton(buttonNumber: Int)
    /// USB or Bluetooth HID foot pedal identified by HID usage page and usage.
    case hidFootPedal(usagePage: UInt32, usage: UInt32)
    /// Presentation clicker or Bluetooth shutter key code.
    case bluetoothClicker(keyCode: UInt16)
    /// Keyboard shortcut identified by virtual key code and modifier bitmask.
    case keyboardShortcut(keyCode: UInt16, modifiers: UInt64)
}

/// Gesture interpretation for a hardware trigger binding.
public enum TriggerGesture: String, Codable, Sendable, Equatable, CaseIterable {
    case holdToTalk
    case tapToToggle
    case doubleTapToggle
}

/// Configured mapping from a hardware trigger to a dictation gesture and mode.
public struct HardwareTriggerBinding: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var source: HardwareTriggerSource
    public var gesture: TriggerGesture
    public var actionMode: DictationActionMode
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        source: HardwareTriggerSource,
        gesture: TriggerGesture,
        actionMode: DictationActionMode,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.source = source
        self.gesture = gesture
        self.actionMode = actionMode
        self.isEnabled = isEnabled
    }
}

/// Normalized hardware input transition fed into `HardwareTriggerPolicy`.
public enum HardwareTriggerEvent: Sendable, Equatable {
    case down(source: HardwareTriggerSource, timestamp: TimeInterval)
    case up(source: HardwareTriggerSource, timestamp: TimeInterval)

    public var source: HardwareTriggerSource {
        switch self {
        case let .down(source, _), let .up(source, _):
            return source
        }
    }

    public var timestamp: TimeInterval {
        switch self {
        case let .down(_, timestamp), let .up(_, timestamp):
            return timestamp
        }
    }
}

/// Pure dictation control command returned by `HardwareTriggerPolicy`.
public enum HardwareTriggerCommand: Sendable, Equatable {
    case start(mode: DictationActionMode, handsFree: Bool)
    case stop
    case ignore
}

/// Pure state machine mapping mouse side buttons (Buttons 3–5), HID foot pedals,
/// Bluetooth clickers, and dual-action keyboard shortcuts into start/stop commands.
public struct HardwareTriggerPolicy: Sendable, Equatable {
    /// Only side/extra mouse buttons are eligible; primary left/right/middle
    /// clicks (0, 1, 2) are never hijacked.
    public static let supportedMouseSideButtons: ClosedRange<Int> = 3...5

    public var bindings: [HardwareTriggerBinding]
    public var doubleTapWindowSeconds: TimeInterval

    private var activeHoldSource: HardwareTriggerSource?
    private var lastDoubleTapCandidate: (source: HardwareTriggerSource, timestamp: TimeInterval)?

    public init(
        bindings: [HardwareTriggerBinding] = [],
        doubleTapWindowSeconds: TimeInterval = 0.35
    ) {
        self.bindings = bindings
        self.doubleTapWindowSeconds = max(0.05, doubleTapWindowSeconds)
        self.activeHoldSource = nil
        self.lastDoubleTapCandidate = nil
    }

    public static func == (lhs: HardwareTriggerPolicy, rhs: HardwareTriggerPolicy) -> Bool {
        lhs.bindings == rhs.bindings
            && lhs.doubleTapWindowSeconds == rhs.doubleTapWindowSeconds
            && lhs.activeHoldSource == rhs.activeHoldSource
            && lhs.lastDoubleTapCandidate?.source == rhs.lastDoubleTapCandidate?.source
            && lhs.lastDoubleTapCandidate?.timestamp == rhs.lastDoubleTapCandidate?.timestamp
    }

    public static func isSupportedMouseSideButton(_ buttonNumber: Int) -> Bool {
        supportedMouseSideButtons.contains(buttonNumber)
    }

    public static func mouseSideButtonDefaults(
        verbatimButton: Int = 4,
        shapeButton: Int = 5
    ) -> [HardwareTriggerBinding] {
        var result: [HardwareTriggerBinding] = []
        if isSupportedMouseSideButton(verbatimButton) {
            result.append(HardwareTriggerBinding(
                source: .mouseSideButton(buttonNumber: verbatimButton),
                gesture: .holdToTalk,
                actionMode: .cleanVerbatim
            ))
        }
        if isSupportedMouseSideButton(shapeButton), shapeButton != verbatimButton {
            result.append(HardwareTriggerBinding(
                source: .mouseSideButton(buttonNumber: shapeButton),
                gesture: .holdToTalk,
                actionMode: .shapeOrCommand
            ))
        }
        return result
    }

    public static func footPedalDefault(
        usagePage: UInt32 = 0x0C,
        usage: UInt32 = 0xE9
    ) -> HardwareTriggerBinding {
        HardwareTriggerBinding(
            source: .hidFootPedal(usagePage: usagePage, usage: usage),
            gesture: .holdToTalk,
            actionMode: .cleanVerbatim
        )
    }

    public static func bluetoothClickerDefault(keyCode: UInt16 = 0x74) -> HardwareTriggerBinding {
        HardwareTriggerBinding(
            source: .bluetoothClicker(keyCode: keyCode),
            gesture: .tapToToggle,
            actionMode: .cleanVerbatim
        )
    }

    public mutating func handle(
        _ event: HardwareTriggerEvent,
        isCurrentlyRecording: Bool
    ) -> HardwareTriggerCommand {
        if case let .mouseSideButton(buttonNumber) = event.source,
           !Self.isSupportedMouseSideButton(buttonNumber) {
            return .ignore
        }

        guard let binding = bindings.first(where: { $0.isEnabled && $0.source == event.source }) else {
            return .ignore
        }

        switch binding.gesture {
        case .holdToTalk:
            switch event {
            case .down:
                guard !isCurrentlyRecording else { return .ignore }
                activeHoldSource = binding.source
                return .start(mode: binding.actionMode, handsFree: false)
            case .up:
                guard isCurrentlyRecording, activeHoldSource == binding.source else { return .ignore }
                activeHoldSource = nil
                return .stop
            }

        case .tapToToggle:
            switch event {
            case .down:
                activeHoldSource = nil
                return isCurrentlyRecording
                    ? .stop
                    : .start(mode: binding.actionMode, handsFree: true)
            case .up:
                return .ignore
            }

        case .doubleTapToggle:
            switch event {
            case let .down(source, timestamp):
                if isCurrentlyRecording {
                    lastDoubleTapCandidate = nil
                    activeHoldSource = nil
                    return .stop
                }
                if let previous = lastDoubleTapCandidate,
                   previous.source == source,
                   timestamp >= previous.timestamp,
                   timestamp - previous.timestamp <= doubleTapWindowSeconds {
                    lastDoubleTapCandidate = nil
                    activeHoldSource = nil
                    return .start(mode: binding.actionMode, handsFree: true)
                }
                lastDoubleTapCandidate = (source, timestamp)
                return .ignore
            case .up:
                return .ignore
            }
        }
    }

    public mutating func reset() {
        activeHoldSource = nil
        lastDoubleTapCandidate = nil
    }
}
