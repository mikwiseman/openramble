// Xcode 16 does not know yet that AVAudioFormat and AVAudioConverter are Sendable.
@preconcurrency import AVFoundation
import CoreAudio
import DictationCore
import Foundation

/// Shares an active background recording's 16 kHz mono microphone stream with
/// concurrent dictation so dictation does not open a second Core Audio input
/// on the same device (especially Bluetooth AirPods, where opening a second
/// stream triggers HFP/A2DP renegotiation, 3-second startup delays, and
/// system-audio tap dropouts).
///
/// If the background recording stops or pauses mid-dictation, the shared input
/// fires `onFormatChanged` so `MicrophoneCapture` seamlessly hot-swaps to a
/// direct hardware HAL input without losing words.
public final class SharedMicrophoneFeed: @unchecked Sendable {
    private struct Publisher {
        let token: UUID
        let deviceID: @Sendable () -> AudioDeviceID?
        let kind: @Sendable () -> MicrophoneKind
        var lastNonZeroAt: ContinuousClock.Instant?
    }

    private final class Subscription: @unchecked Sendable {
        let id = UUID()
        let publisherToken: UUID
        let onSamples: @Sendable ([Float]) -> Void
        let onEnded: @Sendable () -> Void

        init(
            publisherToken: UUID,
            onSamples: @escaping @Sendable ([Float]) -> Void,
            onEnded: @escaping @Sendable () -> Void
        ) {
            self.publisherToken = publisherToken
            self.onSamples = onSamples
            self.onEnded = onEnded
        }
    }

    /// A published feed must have delivered non-zero audio within this window
    /// to be considered healthy enough to share with dictation.
    private static let livenessWindow: Duration = .seconds(2.5)

    private let lock = NSLock()
    private var publisher: Publisher?
    private var subscriptions: [UUID: Subscription] = [:]

    public init() {}

    /// Registers an active `MeetingCapture` microphone stream as available.
    func publish(
        token: UUID,
        deviceID: @escaping @Sendable () -> AudioDeviceID?,
        kind: @escaping @Sendable () -> MicrophoneKind
    ) {
        let ended: [Subscription] = lock.withLock {
            let old = publisher?.token == token ? [] : Array(subscriptions.values)
            if publisher?.token != token {
                subscriptions.removeAll()
            }
            publisher = Publisher(token: token, deviceID: deviceID, kind: kind, lastNonZeroAt: nil)
            return old
        }
        for sub in ended { sub.onEnded() }
    }

    /// Forwards a 16 kHz mono microphone block from the active recording to any
    /// concurrent dictation subscriber.
    func deliver(token: UUID, block: MeetingAudioBlock) {
        guard !block.samples.isEmpty else { return }
        let hasNonZero = block.samples.contains { $0 != 0 }
        let now = ContinuousClock.now
        let subs: [Subscription] = lock.withLock {
            guard var current = publisher, current.token == token else { return [] }
            if hasNonZero {
                current.lastNonZeroAt = now
                publisher = current
            }
            return Array(subscriptions.values)
        }
        for sub in subs {
            sub.onSamples(block.samples)
        }
    }

    /// Removes the active publisher (on pause, stop, or mic failure) and tells
    /// any concurrent dictation subscriber to hot-swap to direct hardware.
    func unpublish(token: UUID) {
        let ended: [Subscription] = lock.withLock {
            guard publisher?.token == token else { return [] }
            publisher = nil
            defer { subscriptions.removeAll() }
            return Array(subscriptions.values)
        }
        for sub in ended { sub.onEnded() }
    }

    /// Returns a live `CaptureInput` riding the active recording's microphone
    /// when it matches `preferredDevice` and is healthy (recently delivered
    /// non-zero audio). Returns `nil` otherwise so dictation opens hardware
    /// directly.
    func openSharedInput(for preferredDevice: AudioDeviceID?) -> (any CaptureInput)? {
        let snapshot: (token: UUID, kind: MicrophoneKind)? = lock.withLock {
            guard let publisher else { return nil }
            guard let lastNonZero = publisher.lastNonZeroAt,
                  lastNonZero.duration(to: .now) <= Self.livenessWindow else {
                return nil
            }
            let activeDevice = publisher.deviceID()
            if let preferredDevice {
                guard activeDevice == preferredDevice else { return nil }
            } else if let activeDevice,
                      let systemDefault = MicrophoneAudioSource.defaultInputDevice(),
                      activeDevice != systemDefault {
                return nil
            }
            return (publisher.token, publisher.kind())
        }
        guard let snapshot else { return nil }
        return SharedMicrophoneCaptureInput(
            feed: self,
            publisherToken: snapshot.token,
            kind: snapshot.kind
        )
    }

    fileprivate func addSubscription(
        publisherToken: UUID,
        onSamples: @escaping @Sendable ([Float]) -> Void,
        onEnded: @escaping @Sendable () -> Void
    ) -> UUID? {
        lock.withLock {
            guard publisher?.token == publisherToken else { return nil }
            let sub = Subscription(
                publisherToken: publisherToken,
                onSamples: onSamples,
                onEnded: onEnded
            )
            subscriptions[sub.id] = sub
            return sub.id
        }
    }

    fileprivate func removeSubscription(id: UUID) {
        lock.withLock {
            _ = subscriptions.removeValue(forKey: id)
        }
    }
}

/// A `CaptureInput` that taps an already-running `MeetingCapture` microphone
/// stream (16 kHz mono Float32). Zero Core Audio setup latency, zero Bluetooth
/// disruption, and seamless handoff back to HAL if the meeting stops mid-take.
final class SharedMicrophoneCaptureInput: CaptureInput, @unchecked Sendable {
    static let audioFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    let format: AVAudioFormat = SharedMicrophoneCaptureInput.audioFormat
    let kind: MicrophoneKind

    private let feed: SharedMicrophoneFeed
    private let publisherToken: UUID
    private let lock = NSLock()
    private var handler: CaptureHandler?
    private var onFormatChanged: (@Sendable () -> Void)?
    private var subscriptionID: UUID?
    private var sampleCursor: AVAudioFramePosition = 0
    private var stopped = false

    init(feed: SharedMicrophoneFeed, publisherToken: UUID, kind: MicrophoneKind) {
        self.feed = feed
        self.publisherToken = publisherToken
        self.kind = kind
    }

    func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
        install(handler, onLost: onLost, onFormatChanged: onLost)
    }

    func install(
        _ handler: @escaping CaptureHandler,
        onLost _: @escaping @Sendable () -> Void,
        onFormatChanged: @escaping @Sendable () -> Void
    ) {
        lock.withLock {
            self.handler = handler
            self.onFormatChanged = onFormatChanged
        }
    }

    func start() throws {
        let endedOnce = OnceFlag()
        let id = feed.addSubscription(
            publisherToken: publisherToken,
            onSamples: { [weak self] samples in
                self?.deliver(samples)
            },
            onEnded: { [weak self] in
                guard endedOnce.claim() else { return }
                self?.sourceEnded()
            }
        )
        guard let id else {
            throw AudioCaptureError.engineUnavailable("shared microphone ended before start")
        }
        let alreadyStopped: Bool = lock.withLock {
            if stopped { return true }
            subscriptionID = id
            return false
        }
        if alreadyStopped {
            feed.removeSubscription(id: id)
        }
    }

    func stop() {
        let id: UUID? = lock.withLock {
            stopped = true
            handler = nil
            onFormatChanged = nil
            defer { subscriptionID = nil }
            return subscriptionID
        }
        if let id {
            feed.removeSubscription(id: id)
        }
    }

    private func deliver(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let (callback, sampleTime): (CaptureHandler?, AVAudioFramePosition) = lock.withLock {
            guard !stopped, let currentHandler = self.handler else { return (nil, 0) }
            let start = sampleCursor
            sampleCursor += AVAudioFramePosition(samples.count)
            return (currentHandler, start)
        }
        guard let callback else { return }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let dst = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: samples.count)
                }
            }
        }
        callback(buffer, AVAudioTime(sampleTime: sampleTime, atRate: format.sampleRate))
    }

    private func sourceEnded() {
        let callback: (@Sendable () -> Void)? = lock.withLock {
            guard !stopped else { return nil }
            return onFormatChanged
        }
        callback?()
    }
}
