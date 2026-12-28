import Foundation

/// Why a live dictation microphone stream stopped delivering usable audio.
public enum CaptureStreamStallReason: Sendable, Equatable {
    /// Hardware stopped delivering buffers (or never delivered one after start).
    case noAudioArriving
    /// Buffers kept arriving, but every single sample was bit-exact digital zero
    /// continuously (for example a Bluetooth headset whose SCO link dropped).
    case silentDigitalStream
}

/// Pure liveness policy for a running dictation microphone.
///
/// A healthy microphone — even in a quiet room — always carries tiny non-zero
/// thermal/ADC/codec noise (measured max exact-zero run <= 0.25 s across hours
/// of built-in and AirPods recordings). A Bluetooth headset whose SCO call link
/// drops mid-take or that stays attached to another device instead delivers
/// bit-exact `0.0` buffers or stops firing callbacks altogether without sending
/// any Core Audio disconnect event.
///
/// Pure value type with injectable thresholds: no timers, no Core Audio.
public struct CaptureStreamHealth: Sendable, Equatable {
    public struct Thresholds: Sendable, Equatable {
        public var startupNoFrames: TimeInterval
        public var bluetoothStartupNoFrames: TimeInterval
        public var midTakeNoFrames: TimeInterval
        public var initialDigitalSilence: TimeInterval
        public var bluetoothInitialDigitalSilence: TimeInterval
        public var midTakeDigitalSilence: TimeInterval
        public var maxRecoveryAttempts: Int
        public var maxTotalRecoveryAttempts: Int

        public init(
            startupNoFrames: TimeInterval = 3.0,
            bluetoothStartupNoFrames: TimeInterval = 4.5,
            midTakeNoFrames: TimeInterval = 2.5,
            initialDigitalSilence: TimeInterval = 3.5,
            bluetoothInitialDigitalSilence: TimeInterval = 4.5,
            midTakeDigitalSilence: TimeInterval = 3.0,
            maxRecoveryAttempts: Int = 1,
            maxTotalRecoveryAttempts: Int = 3
        ) {
            self.startupNoFrames = startupNoFrames
            self.bluetoothStartupNoFrames = bluetoothStartupNoFrames
            self.midTakeNoFrames = midTakeNoFrames
            self.initialDigitalSilence = initialDigitalSilence
            self.bluetoothInitialDigitalSilence = bluetoothInitialDigitalSilence
            self.midTakeDigitalSilence = midTakeDigitalSilence
            self.maxRecoveryAttempts = maxRecoveryAttempts
            self.maxTotalRecoveryAttempts = maxTotalRecoveryAttempts
        }

        public static let standard = Thresholds()
    }

    public enum Verdict: Sendable, Equatable {
        case healthy
        case recover(CaptureStreamStallReason)
        case failed(CaptureStreamStallReason)
    }

    public private(set) var kind: MicrophoneKind
    public let thresholds: Thresholds
    private var inputStartedAt: TimeInterval
    private var lastCallbackAt: TimeInterval?
    private var receivedAnyFrames = false
    private var receivedNonZero = false
    private var exactZeroRunStartedAt: TimeInterval?
    private var consecutiveRecoveryAttempts = 0
    private var totalRecoveryAttempts = 0

    public init(
        kind: MicrophoneKind,
        startedAt: TimeInterval = 0,
        thresholds: Thresholds = .standard
    ) {
        self.kind = kind
        self.inputStartedAt = startedAt
        self.thresholds = thresholds
    }

    public mutating func observe(samples: [Float], at now: TimeInterval) {
        lastCallbackAt = now
        receivedAnyFrames = true
        if samples.contains(where: { $0 != 0 }) {
            receivedNonZero = true
            exactZeroRunStartedAt = nil
            consecutiveRecoveryAttempts = 0
        } else if exactZeroRunStartedAt == nil {
            exactZeroRunStartedAt = now
        }
    }

    public mutating func noteInputRestarted(kind: MicrophoneKind, at now: TimeInterval) {
        consecutiveRecoveryAttempts += 1
        totalRecoveryAttempts += 1
        self.kind = kind
        inputStartedAt = now
        lastCallbackAt = nil
        receivedAnyFrames = false
        receivedNonZero = false
        exactZeroRunStartedAt = nil
    }

    /// Format-change reconfiguration is not a stall recovery — reset timing
    /// without spending the stall-recovery budget. With `mayBeginSilent` another
    /// kind of device (built-in -> AirPods) is also allowed the silence that a
    /// device begins with, so that Bluetooth gets its full time to start.
    public mutating func noteInputReconfigured(
        kind: MicrophoneKind, at now: TimeInterval, mayBeginSilent: Bool = false
    ) {
        if mayBeginSilent, kind != self.kind {
            receivedNonZero = false
        }
        self.kind = kind
        inputStartedAt = now
        lastCallbackAt = nil
        receivedAnyFrames = false
        exactZeroRunStartedAt = nil
    }

    public func evaluate(at now: TimeInterval) -> Verdict {
        let epsilon = 1e-9
        if !receivedAnyFrames {
            let limit = kind == .bluetooth ? thresholds.bluetoothStartupNoFrames : thresholds.startupNoFrames
            if now - inputStartedAt + epsilon >= limit {
                return decision(for: .noAudioArriving)
            }
        } else if let lastCallbackAt, now - lastCallbackAt + epsilon >= thresholds.midTakeNoFrames {
            return decision(for: .noAudioArriving)
        }

        if let exactZeroRunStartedAt {
            let limit: TimeInterval
            if receivedNonZero {
                limit = thresholds.midTakeDigitalSilence
            } else {
                limit = kind == .bluetooth ? thresholds.bluetoothInitialDigitalSilence : thresholds.initialDigitalSilence
            }
            if now - exactZeroRunStartedAt + epsilon >= limit {
                return decision(for: .silentDigitalStream)
            }
        }

        return .healthy
    }

    private func decision(for reason: CaptureStreamStallReason) -> Verdict {
        if consecutiveRecoveryAttempts < thresholds.maxRecoveryAttempts,
           totalRecoveryAttempts < thresholds.maxTotalRecoveryAttempts {
            return .recover(reason)
        }
        return .failed(reason)
    }
}
