import Foundation

/// Transport class for an audio input or output route.
///
/// Uses transport categories rather than user device names so personal names
/// ("Anna's AirPods") never need to cross policy or diagnostic boundaries.
public enum AudioDeviceTransport: String, Codable, Sendable, Equatable, CaseIterable {
    case builtIn
    case usb
    case thunderbolt
    case bluetoothHFP
    case bluetoothA2DP
    case wiredJack
    case airPlay
    case virtual
    case other
}

/// Platform-independent snapshot of one audio input or output device.
public struct AudioDeviceDescriptor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let transport: AudioDeviceTransport
    public let isDefault: Bool
    public let isBuiltIn: Bool
    public let sampleRate: Double?
    public let hasInput: Bool
    public let hasOutput: Bool

    public init(
        id: String,
        transport: AudioDeviceTransport,
        isDefault: Bool = false,
        isBuiltIn: Bool = false,
        sampleRate: Double? = nil,
        hasInput: Bool = true,
        hasOutput: Bool = false
    ) {
        self.id = id
        self.transport = transport
        self.isDefault = isDefault
        self.isBuiltIn = isBuiltIn
        self.sampleRate = sampleRate
        self.hasInput = hasInput
        self.hasOutput = hasOutput
    }
}

/// Result of selecting a microphone route for a dictation take.
public struct AudioRoutingDecision: Sendable, Equatable {
    public enum Reason: String, Sendable, Equatable {
        case userPinnedDevice
        case bluetoothA2DPShieldPreferExternalUSB
        case bluetoothA2DPShieldPreferWired
        case bluetoothA2DPShieldPreferBuiltIn
        case bluetoothA2DPShieldPreferOtherNonBluetooth
        case systemDefaultNonBluetooth
        case bluetoothOnlyAvailable
        case noInputAvailable
    }

    public let selectedInputID: String?
    public let reason: Reason
    /// Whether selecting this input keeps Bluetooth headphones in stereo A2DP
    /// rather than dropping the link to narrowband HFP SCO.
    public let preservesA2DP: Bool

    public init(selectedInputID: String?, reason: Reason, preservesA2DP: Bool) {
        self.selectedInputID = selectedInputID
        self.reason = reason
        self.preservesA2DP = preservesA2DP
    }
}

/// Pure input-selection rule preferring MacBook/USB/iPhone built-in microphones
/// over Bluetooth HFP SCO whenever Bluetooth headphones are active, preserving
/// stereo A2DP audio playback and avoiding Bluetooth headset wind/SCO artifacts.
public struct AudioRoutingPolicy: Codable, Sendable, Equatable {
    public var protectBluetoothA2DP: Bool
    public var preferExternalMicOverBuiltIn: Bool
    public var pinnedInputDeviceID: String?

    public init(
        protectBluetoothA2DP: Bool = true,
        preferExternalMicOverBuiltIn: Bool = true,
        pinnedInputDeviceID: String? = nil
    ) {
        self.protectBluetoothA2DP = protectBluetoothA2DP
        self.preferExternalMicOverBuiltIn = preferExternalMicOverBuiltIn
        self.pinnedInputDeviceID = pinnedInputDeviceID
    }

    public func selectInput(
        availableInputs: [AudioDeviceDescriptor],
        activeOutput: AudioDeviceDescriptor?
    ) -> AudioRoutingDecision {
        let inputs = availableInputs.filter(\.hasInput)
        guard !inputs.isEmpty else {
            return AudioRoutingDecision(selectedInputID: nil, reason: .noInputAvailable, preservesA2DP: true)
        }

        let bluetoothOutputActive = activeOutput.map {
            $0.transport == .bluetoothA2DP || $0.transport == .bluetoothHFP
        } ?? false

        if let pinnedID = pinnedInputDeviceID,
           let pinned = inputs.first(where: { $0.id == pinnedID }) {
            let preserves = !bluetoothOutputActive || pinned.transport != .bluetoothHFP
            return AudioRoutingDecision(
                selectedInputID: pinned.id,
                reason: .userPinnedDevice,
                preservesA2DP: preserves
            )
        }

        // The shield is for the moment macOS hands the microphone to the
        // headphones. When the default input is anything else, the headphones
        // already keep their stereo sound and the person's own choice stands:
        // taking the first USB input instead would record from a webcam.
        let defaultInput = inputs.first(where: \.isDefault)
        let defaultIsBluetooth = defaultInput.map {
            $0.transport == .bluetoothHFP || $0.transport == .bluetoothA2DP
        } ?? bluetoothOutputActive
        let shieldEngaged = protectBluetoothA2DP && defaultIsBluetooth

        if shieldEngaged {
            let externalUSB = pickPreferred(from: inputs) {
                $0.transport == .usb || $0.transport == .thunderbolt
            }
            let wired = pickPreferred(from: inputs) {
                $0.transport == .wiredJack
            }
            let builtIn = pickPreferred(from: inputs) {
                $0.transport == .builtIn || $0.isBuiltIn
            }
            let otherPhysical = pickPreferred(from: inputs) {
                $0.transport != .bluetoothHFP && $0.transport != .bluetoothA2DP && $0.transport != .virtual
            }

            if preferExternalMicOverBuiltIn {
                if let usb = externalUSB {
                    return AudioRoutingDecision(
                        selectedInputID: usb.id,
                        reason: .bluetoothA2DPShieldPreferExternalUSB,
                        preservesA2DP: true
                    )
                }
                if let wired {
                    return AudioRoutingDecision(
                        selectedInputID: wired.id,
                        reason: .bluetoothA2DPShieldPreferWired,
                        preservesA2DP: true
                    )
                }
                if let builtIn {
                    return AudioRoutingDecision(
                        selectedInputID: builtIn.id,
                        reason: .bluetoothA2DPShieldPreferBuiltIn,
                        preservesA2DP: true
                    )
                }
            } else {
                if let builtIn {
                    return AudioRoutingDecision(
                        selectedInputID: builtIn.id,
                        reason: .bluetoothA2DPShieldPreferBuiltIn,
                        preservesA2DP: true
                    )
                }
                if let wired {
                    return AudioRoutingDecision(
                        selectedInputID: wired.id,
                        reason: .bluetoothA2DPShieldPreferWired,
                        preservesA2DP: true
                    )
                }
                if let usb = externalUSB {
                    return AudioRoutingDecision(
                        selectedInputID: usb.id,
                        reason: .bluetoothA2DPShieldPreferExternalUSB,
                        preservesA2DP: true
                    )
                }
            }

            if let otherPhysical {
                return AudioRoutingDecision(
                    selectedInputID: otherPhysical.id,
                    reason: .bluetoothA2DPShieldPreferOtherNonBluetooth,
                    preservesA2DP: true
                )
            }

            let fallback = defaultInput ?? inputs[0]
            return AudioRoutingDecision(
                selectedInputID: fallback.id,
                reason: .bluetoothOnlyAvailable,
                preservesA2DP: fallback.transport != .bluetoothHFP
            )
        }

        if let defaultInput {
            let preserves = !bluetoothOutputActive || defaultInput.transport != .bluetoothHFP
            let reason: AudioRoutingDecision.Reason = defaultInput.transport == .bluetoothHFP
                ? .bluetoothOnlyAvailable
                : .systemDefaultNonBluetooth
            return AudioRoutingDecision(
                selectedInputID: defaultInput.id,
                reason: reason,
                preservesA2DP: preserves
            )
        }

        let fallback = inputs.first(where: { $0.transport != .virtual }) ?? inputs[0]
        return AudioRoutingDecision(
            selectedInputID: fallback.id,
            reason: fallback.transport == .bluetoothHFP ? .bluetoothOnlyAvailable : .systemDefaultNonBluetooth,
            preservesA2DP: !bluetoothOutputActive || fallback.transport != .bluetoothHFP
        )
    }

    private func pickPreferred(
        from inputs: [AudioDeviceDescriptor],
        matching predicate: (AudioDeviceDescriptor) -> Bool
    ) -> AudioDeviceDescriptor? {
        let candidates = inputs.filter(predicate)
        return candidates.first(where: \.isDefault) ?? candidates.first
    }
}
