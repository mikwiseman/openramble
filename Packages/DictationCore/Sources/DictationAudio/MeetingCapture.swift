import AVFoundation
import DictationCore
import Foundation

/// A long recording: two sources in, one stereo file out, for as long as it
/// takes.
///
/// Nothing here holds audio in memory beyond a jitter window. Blocks arrive
/// from the sources' own threads, are placed on the shared timeline, and go
/// to disk; the file on disk is the recording, and everything else — levels
/// for the meters, health for the honesty strip, the summary at the end — is
/// derived from what passed through.
///
/// Recording is structurally separate from transcription. This actor lives
/// in `DictationAudio`, which cannot import the recognition package; its only
/// edge toward the engine is the frame count it exposes. A stalled decoder
/// cannot stop a recording, by the package graph rather than by promise.
public actor MeetingCapture {
    public enum State: Sendable, Equatable {
        case idle
        case recording
        case paused
        case stopped
    }

    public enum Failure: Error, Sendable, Equatable {
        case notIdle
        case notRecording
        case cannotCreateDirectory(String)
        case writeFailed(String)
        case diskFull
        case microphone(MeetingSourceFailure)
        case systemAudio(MeetingSourceFailure)
    }

    /// The loudest sample per channel over the last stretch, 0…1, for meters.
    public struct Levels: Sendable, Equatable {
        public var microphone: Float
        public var system: Float
        public static let silent = Levels(microphone: 0, system: 0)

        public init(microphone: Float, system: Float) {
            self.microphone = microphone
            self.system = system
        }
    }

    /// Per-channel evidence for "is audio actually arriving?".
    public struct ChannelHealth: Sendable, Equatable {
        public var everDeliveredBuffers: Bool
        public var everDeliveredAudio: Bool
        public var lastBlockAt: ContinuousClock.Instant?
        public var lastAudibleAt: ContinuousClock.Instant?
        /// Most recent buffer containing any non-zero sample (even quiet-room
        /// thermal/codec noise below `audibleThreshold`). Distinguishes a quiet
        /// room from a digitally dead/SCO-dropped stream of exact zeros.
        public var lastNonZeroAt: ContinuousClock.Instant?

        public init(
            everDeliveredBuffers: Bool,
            everDeliveredAudio: Bool,
            lastBlockAt: ContinuousClock.Instant? = nil,
            lastAudibleAt: ContinuousClock.Instant? = nil,
            lastNonZeroAt: ContinuousClock.Instant? = nil
        ) {
            self.everDeliveredBuffers = everDeliveredBuffers
            self.everDeliveredAudio = everDeliveredAudio
            self.lastBlockAt = lastBlockAt
            self.lastAudibleAt = lastAudibleAt
            self.lastNonZeroAt = lastNonZeroAt
        }

        public static let none = ChannelHealth(everDeliveredBuffers: false, everDeliveredAudio: false)
    }

    /// What the recording turned out to be, handed back at stop.
    public struct Summary: Sendable, Equatable {
        public let frameCount: Int
        public let duration: TimeInterval
        public let microphoneDeviceName: String?
        public let microphoneEverDeliveredBuffers: Bool
        public let microphoneEverDeliveredAudio: Bool
        public let systemAudio: SystemAudioSummary
        public let gaps: [MeetingGap]
        public let pauses: [MeetingInterval]
        public let endReason: MeetingEndReason

        public init(
            frameCount: Int,
            duration: TimeInterval,
            microphoneDeviceName: String?,
            microphoneEverDeliveredBuffers: Bool = false,
            microphoneEverDeliveredAudio: Bool = false,
            systemAudio: SystemAudioSummary,
            gaps: [MeetingGap],
            pauses: [MeetingInterval],
            endReason: MeetingEndReason
        ) {
            self.frameCount = frameCount
            self.duration = duration
            self.microphoneDeviceName = microphoneDeviceName
            self.microphoneEverDeliveredBuffers = microphoneEverDeliveredBuffers
            self.microphoneEverDeliveredAudio = microphoneEverDeliveredAudio
            self.systemAudio = systemAudio
            self.gaps = gaps
            self.pauses = pauses
            self.endReason = endReason
        }
    }

    /// Anything above this counts as audio rather than line noise. Well
    /// below speech (the segmenter's floor is 0.005 on the far side) so a
    /// quiet voice there still proves the tap alive.
    public static let audibleThreshold: Float = 0.0005

    public let directory: URL
    public private(set) var state: State = .idle

    private let microphone: (any MeetingAudioSource)?
    private let systemAudio: (any MeetingAudioSource)?
    private let pipeline: MeetingPipeline
    private let onFailure: @Sendable (Failure) -> Void
    /// Played when the other side starts being captured — see `SystemAudioProbe`.
    private let probe: @Sendable () -> Void
    private var startedAt: Date?
    private var pauses: [MeetingInterval] = []
    private var pausedAt: Date?
    private var endReason: MeetingEndReason?
    private var lastRecoveryAt: [MeetingChannel: ContinuousClock.Instant] = [:]
    private var recoveryAttempts: [MeetingChannel: Int] = [:]
    private let recoveryCooldown: Duration
    private let routeRestartDelay: Duration
    private let routeRestartRetryDelays: [Duration]
    private var restartTasks: [MeetingChannel: Task<Void, Never>] = [:]
    private var silentClockTask: Task<Void, Never>?
    /// When the quiet timeline began, and how much of it is written.
    private var silence: (began: SuspendingClock.Instant, samples: Int)?
    private let sharedMicrophoneFeed: SharedMicrophoneFeed?
    private let sharedFeedToken = UUID()

    private static let maxRecoveriesPerChannel = 6

    /// - Parameters:
    ///   - directory: where `audio.wav` and `peaks.bin` go; created if needed.
    ///   - systemAudio: `nil` records the microphone only, deliberately. The
    ///     file still has two channels so the format never changes.
    ///   - segmentParameters: `nil` selects each channel's capture default;
    ///     an explicit value applies unchanged to both channels.
    ///   - onLevels: meter updates, about ten a second, from a background queue.
    ///   - onFailure: the recording stopped itself, or one side did. Never
    ///     called for something the caller asked for.
    ///   - onSegment: a stretch of one channel that is on disk and worth a
    ///     decode. Delivered from a background queue, in file order per
    ///     channel, including the tails at pause and stop.
    public init(
        directory: URL,
        microphone: (any MeetingAudioSource)?,
        systemAudio: (any MeetingAudioSource)?,
        segmentParameters: MeetingSegmentPolicy.Parameters? = nil,
        onLevels: @escaping @Sendable (Levels) -> Void = { _ in },
        onSegment: @escaping @Sendable (MeetingSegmentRef) -> Void = { _ in },
        onFailure: @escaping @Sendable (Failure) -> Void = { _ in },
        freeBytes: @escaping @Sendable (URL) -> Int64? = FreeSpace.bytes(at:),
        probe: @escaping @Sendable () -> Void = SystemAudioProbe.play,
        audioSink: (any MeetingAudioBlockSink)? = nil,
        routeRestartDelay: Duration = .milliseconds(150),
        routeRestartRetryDelays: [Duration] = [.milliseconds(250), .milliseconds(600), .milliseconds(1_200)],
        recoveryCooldown: Duration = .seconds(20),
        sharedMicrophoneFeed: SharedMicrophoneFeed? = nil
    ) {
        self.directory = directory
        self.microphone = microphone
        self.systemAudio = systemAudio
        self.onFailure = onFailure
        self.probe = probe
        self.routeRestartDelay = routeRestartDelay
        self.routeRestartRetryDelays = routeRestartRetryDelays
        self.recoveryCooldown = recoveryCooldown
        self.sharedMicrophoneFeed = sharedMicrophoneFeed
        var active: Set<MeetingChannel> = []
        if microphone != nil { active.insert(.microphone) }
        if systemAudio != nil { active.insert(.system) }
        pipeline = MeetingPipeline(
            writer: MeetingWriter(directory: directory),
            activeChannels: active,
            segmentParameters: segmentParameters,
            onLevels: onLevels,
            onSegment: onSegment,
            freeBytes: { freeBytes(directory) },
            audioSink: audioSink
        )
    }

    // MARK: - Reading

    /// Frames on disk: the recording's own clock, pauses excluded.
    public var frameCount: Int { pipeline.frameCount }

    /// The end of captured audio, including the aligner's jitter window.
    /// The duration and the on-disk frame count still describe the file.
    nonisolated public var recordedThrough: Int { pipeline.recordedThrough }

    /// The actual inputs that contributed to a voice note, even after stop.
    /// An unknown device is represented by nil. No device IDs go to disk.
    nonisolated public func microphoneUIDs(in frames: Range<Int>) -> Set<String?> {
        pipeline.microphoneUIDs(in: frames)
    }

    public var duration: TimeInterval { Double(pipeline.frameCount) / Double(MeetingWriter.sampleRate) }
    public var levels: Levels { pipeline.levels }
    public func health(of channel: MeetingChannel) -> ChannelHealth { pipeline.health(of: channel) }
    public var audioURL: URL { pipeline.audioURL }

    // MARK: - Lifecycle

    public func start() throws {
        guard state == .idle else { throw Failure.notIdle }
        if let free = pipeline.freeBytes(), MeetingDiskPolicy.verdictToStart(freeBytes: free) == .tooLowToStart {
            throw Failure.diskFull
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw Failure.cannotCreateDirectory(error.localizedDescription)
        }
        do {
            try pipeline.open()
        } catch {
            pipeline.abandon()
            throw Failure.writeFailed(String(describing: error))
        }
        pipeline.anchor()
        do {
            try startSources()
        } catch {
            // The writer is already open when a source reports a permission
            // or device error. Close every resource before propagating it so
            // a retry never inherits an open descriptor or partial state.
            stopSources()
            _ = pipeline.finish()
            throw error
        }
        if systemAudio != nil { probe() }
        startedAt = Date()
        state = .recording
    }

    public func pause() throws {
        guard state == .recording else { throw Failure.notRecording }
        stopSources()
        pipeline.settle()
        pausedAt = Date()
        state = .paused
    }

    public func resume() throws {
        guard state == .paused else { throw Failure.notRecording }
        // The pause writes the last block, and that may have been the one
        // that failed. Nothing said from here on would be kept.
        switch pipeline.stoppedBy {
        case .diskFull?: throw Failure.diskFull
        case let .write(message)?: throw Failure.writeFailed(message)
        case nil: break
        }
        if let pausedAt, let startedAt {
            pauses.append(MeetingInterval(
                start: pausedAt.timeIntervalSince(startedAt),
                end: Date().timeIntervalSince(startedAt)
            ))
        }
        pausedAt = nil
        // The timeline is recording time, not wall time: re-anchor so the
        // next block lands right after the last one written.
        pipeline.anchor()
        try startSources()
        state = .recording
    }

    /// End the recording and make the file whole.
    ///
    /// The sources stop first, so nothing new arrives; then the pipeline
    /// flushes its jitter window and seals the file. That order is what
    /// keeps the last word: stopping the writer first would discard whatever
    /// was still in flight.
    public func stop() throws -> Summary {
        guard state == .recording || state == .paused else { throw Failure.notRecording }
        stopSources()
        if state == .paused, let pausedAt, let startedAt {
            pauses.append(MeetingInterval(
                start: pausedAt.timeIntervalSince(startedAt),
                end: Date().timeIntervalSince(startedAt)
            ))
        }
        state = .stopped
        let result = pipeline.finish()
        // A sealing failure is still a recording: whatever reached disk is
        // kept, and the reason travels in the summary rather than as a thrown
        // error that would lose the rest of it.
        let reason = endReason ?? (result.error == nil ? .stoppedByUser : .writeFailed)
        let microphoneHealth = pipeline.health(of: .microphone)
        let systemHealth = pipeline.health(of: .system)
        let summary = Summary(
            frameCount: result.frameCount,
            duration: Double(result.frameCount) / Double(MeetingWriter.sampleRate),
            microphoneDeviceName: microphone?.deviceName,
            microphoneEverDeliveredBuffers: microphoneHealth.everDeliveredBuffers,
            microphoneEverDeliveredAudio: microphoneHealth.everDeliveredAudio,
            systemAudio: SystemAudioSummary(
                wasRequested: systemAudio != nil,
                everDeliveredBuffers: systemHealth.everDeliveredBuffers,
                everDeliveredAudio: systemHealth.everDeliveredAudio,
                outputTransport: systemAudio?.deviceName
            ),
            gaps: result.gaps,
            pauses: pauses,
            endReason: reason
        )
        return summary
    }

    // MARK: - Sources

    private func startSources() throws {
        let pipeline = pipeline
        pipeline.onDiskOrWriteFailure = { [weak self] failure in
            guard let self else { return }
            Task { await self.pipelineFailed(failure) }
        }
        if let microphone {
            let feed = sharedMicrophoneFeed
            let token = sharedFeedToken
            do {
                try microphone.start(
                    onBlock: {
                        feed?.deliver(token: token, block: $0)
                        pipeline.ingest(.microphone, $0)
                    },
                    onFailure: { [weak self] failure in
                        guard let self else { return }
                        Task { await self.sourceFailed(.microphone, failure) }
                    }
                )
                let micSource = microphone as? MicrophoneAudioSource
                feed?.publish(
                    token: token,
                    deviceID: { micSource?.activeDeviceID },
                    kind: { micSource?.activeMicrophoneKind ?? .other }
                )
            } catch let failure as MeetingSourceFailure {
                // A meeting still has the other side. Aborting would throw
                // away everyone else because our microphone would not start.
                // A voice note has no other side, so it remains a hard error.
                if systemAudio == nil { throw Failure.microphone(failure) }
                pipeline.markDown(.microphone, reason: .microphoneUnavailable)
                onFailure(.microphone(failure))
            }
        }
        guard let systemAudio else {
            if microphone == nil { startSilentClock() }
            return
        }
        do {
            try systemAudio.start(
                onBlock: { pipeline.ingest(.system, $0) },
                onFailure: { [weak self] failure in
                    guard let self else { return }
                    Task { await self.sourceFailed(.system, failure) }
                }
            )
        } catch let failure as MeetingSourceFailure {
            // The other side could not be started. The microphone is already
            // recording and stays that way: a permission that was not
            // granted must never cost the person the recording they pressed
            // the button for. It costs them a channel, and that is said.
            pipeline.markDown(.system, reason: .systemAudioStalled)
            onFailure(.systemAudio(failure))
        }
    }

    private func stopSources() {
        for task in restartTasks.values { task.cancel() }
        restartTasks.removeAll()
        writeSilence()
        silence = nil
        silentClockTask?.cancel()
        silentClockTask = nil
        sharedMicrophoneFeed?.unpublish(token: sharedFeedToken)
        microphone?.stop()
        systemAudio?.stop()
    }

    /// A screen recording can intentionally have no microphone and no system
    /// audio. Keep a quiet 16 kHz timeline in that case so the video writer
    /// still receives aligned PCM and produces a valid audio track.
    private func startSilentClock() {
        guard silentClockTask == nil else { return }
        silence = (SuspendingClock.now, 0)
        silentClockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                await self?.writeSilence()
            }
        }
    }

    /// As much silence as time has passed. A timer wakes a little late every
    /// time, and very late on a busy Mac: counting its calls would make the
    /// sound shorter than the picture.
    private func writeSilence() {
        guard let silence else { return }
        let passed = silence.began.duration(to: SuspendingClock.now) / .seconds(1)
        let due = Int(passed * Double(MeetingWriter.sampleRate)) - silence.samples
        guard due > 0 else { return }
        self.silence?.samples += due
        pipeline.ingest(
            .microphone,
            MeetingAudioBlock(hostNanoseconds: nil, samples: [Float](repeating: 0, count: due))
        )
    }

    /// The microphone has been delivering silence (or stopped delivering
    /// buffers) while the rest of the recording is alive. Stop it, drop a
    /// pinned device, and start again on the default input. Rate-limited by
    /// `recoveryCooldown` and bounded per recording so a permanently silent
    /// device never loops, while a mid-meeting Bluetooth drop can still recover.
    public func recoverMicrophone() {
        guard state == .recording else { return }
        guard let microphone else { return }
        guard allowRecovery(for: .microphone) else { return }
        restartTasks.removeValue(forKey: .microphone)?.cancel()
        microphone.stop()
        pipeline.markDown(.microphone, reason: .microphoneUnavailable)
        microphone.prepareForRecovery()
        let feed = sharedMicrophoneFeed
        let token = sharedFeedToken
        do {
            try microphone.start(
                onBlock: { [pipeline] in
                    feed?.deliver(token: token, block: $0)
                    pipeline.ingest(.microphone, $0)
                },
                onFailure: { [weak self] failure in
                    guard let self else { return }
                    Task { await self.sourceFailed(.microphone, failure) }
                }
            )
            let micSource = microphone as? MicrophoneAudioSource
            feed?.publish(
                token: token,
                deviceID: { micSource?.activeDeviceID },
                kind: { micSource?.activeMicrophoneKind ?? .other }
            )
        } catch let error as MeetingSourceFailure {
            feed?.unpublish(token: token)
            onFailure(.microphone(error))
        } catch {
            feed?.unpublish(token: token)
            onFailure(.microphone(.startFailed(String(describing: error))))
        }
    }

    /// Rebuilds the system audio tap when the other side went silent or stayed
    /// unheard (for example after an AirPods A2DP<->HFP switch). Rate-limited
    /// and bounded per recording.
    public func recoverSystemAudio() {
        guard state == .recording else { return }
        guard let systemAudio else { return }
        guard allowRecovery(for: .system) else { return }
        restartTasks.removeValue(forKey: .system)?.cancel()
        systemAudio.stop()
        pipeline.markDown(.system, reason: .systemAudioRouteChange)
        do {
            try systemAudio.start(
                onBlock: { [pipeline] in pipeline.ingest(.system, $0) },
                onFailure: { [weak self] failure in
                    guard let self else { return }
                    Task { await self.sourceFailed(.system, failure) }
                }
            )
            probe()
        } catch let error as MeetingSourceFailure {
            onFailure(.systemAudio(error))
        } catch {
            onFailure(.systemAudio(.startFailed(String(describing: error))))
        }
    }

    private func allowRecovery(for channel: MeetingChannel) -> Bool {
        let now = ContinuousClock.now
        if let last = lastRecoveryAt[channel], last.duration(to: now) < recoveryCooldown {
            return false
        }
        let count = recoveryAttempts[channel, default: 0]
        guard count < Self.maxRecoveriesPerChannel else { return false }
        lastRecoveryAt[channel] = now
        recoveryAttempts[channel] = count + 1
        return true
    }

    private func sourceFailed(_ channel: MeetingChannel, _ failure: MeetingSourceFailure) {
        guard state == .recording else { return }
        pipeline.markDown(
            channel,
            reason: channel == .microphone
                ? .microphoneUnavailable
                : (failure == .configurationChanged ? .systemAudioRouteChange : .systemAudioStalled)
        )
        switch (channel, failure) {
        case (.microphone, .configurationChanged), (.system, .configurationChanged):
            scheduleCoalescedRestart(for: channel)
        case (.microphone, _):
            onFailure(.microphone(failure))
        case (.system, _):
            onFailure(.systemAudio(failure))
        }
    }

    /// Coalesces bursts of Core Audio route/format notifications (common during
    /// Bluetooth A2DP<->HFP transitions) into one restart, and retries transient
    /// start failures briefly before surfacing a channel failure.
    private func scheduleCoalescedRestart(for channel: MeetingChannel) {
        guard restartTasks[channel] == nil else { return }
        let source: (any MeetingAudioSource)? = channel == .microphone ? microphone : systemAudio
        guard let source else { return }
        source.stop()

        let settleDelay = routeRestartDelay
        let retryDelays = routeRestartRetryDelays
        restartTasks[channel] = Task { [weak self] in
            if settleDelay > .zero {
                try? await Task.sleep(for: settleDelay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.performCoalescedRestart(for: channel, retryDelays: retryDelays)
        }
    }

    private func performCoalescedRestart(for channel: MeetingChannel, retryDelays: [Duration]) async {
        defer { restartTasks[channel] = nil }
        guard state == .recording else { return }
        let source: (any MeetingAudioSource)? = channel == .microphone ? microphone : systemAudio
        guard let source else { return }

        var lastError: MeetingSourceFailure = .startFailed("failed to restart source")
        for attempt in 0...retryDelays.count {
            guard state == .recording, !Task.isCancelled else { return }
            if attempt > 0 {
                try? await Task.sleep(for: retryDelays[attempt - 1])
                guard state == .recording, !Task.isCancelled else { return }
            }
            do {
                let feed = channel == .microphone ? sharedMicrophoneFeed : nil
                let token = sharedFeedToken
                try source.start(
                    onBlock: { [pipeline] in
                        feed?.deliver(token: token, block: $0)
                        pipeline.ingest(channel, $0)
                    },
                    onFailure: { [weak self] failure in
                        guard let self else { return }
                        Task { await self.sourceFailed(channel, failure) }
                    }
                )
                if channel == .system { probe() }
                return
            } catch let error as MeetingSourceFailure {
                lastError = error
            } catch {
                lastError = .startFailed(String(describing: error))
            }
        }
        guard state == .recording else { return }
        if channel == .microphone {
            sharedMicrophoneFeed?.unpublish(token: sharedFeedToken)
            onFailure(.microphone(lastError))
        } else {
            onFailure(.systemAudio(lastError))
        }
    }

    private func pipelineFailed(_ failure: MeetingPipeline.Failure) {
        guard state == .recording || state == .paused else { return }
        switch failure {
        case .diskFull:
            endReason = .diskFull
            onFailure(.diskFull)
        case let .write(message):
            endReason = .writeFailed
            onFailure(.writeFailed(message))
        }
    }
}

/// The part that runs off the actor: one serial queue that owns the clocks,
/// the aligner and the writer, so blocks from two threads are placed in the
/// order they are received and nothing is reordered by scheduling.
final class MeetingPipeline: @unchecked Sendable {
    enum Failure: Sendable, Equatable {
        case diskFull
        case write(String)
    }

    struct Result: Sendable {
        let frameCount: Int
        let gaps: [MeetingGap]
        let error: MeetingWriter.Failure?
    }

    private let queue = DispatchQueue(label: "is.waiwai.dictation.meeting-pipeline", qos: .userInitiated)
    // Coalesce adjacent blocks from one device. Record overlapping routes
    // separately in case a clock resynchronization moves a block backwards.
    private var inputs: [(uid: String?, frames: Range<Int>)] = []
    private let queueKey = DispatchSpecificKey<Void>()
    private let writer: MeetingWriter
    private let activeChannels: Set<MeetingChannel>
    private let onLevels: @Sendable (MeetingCapture.Levels) -> Void
    private let onSegment: @Sendable (MeetingSegmentRef) -> Void
    private let freeBytesQuery: @Sendable () -> Int64?
    private let audioSink: (any MeetingAudioBlockSink)?
    var onDiskOrWriteFailure: (@Sendable (Failure) -> Void)?
    /// One per active channel, fed with what was written — so a segment is a
    /// position in the file, never a position in memory.
    private var policies: [MeetingChannel: MeetingSegmentPolicy] = [:]
    private var crossTalk = CrossTalkGate()
    private var heldMicrophone: [(peak: Float, count: Int)] = []
    private var heldMicrophoneFrames = 0

    // Owned by `queue`.
    private var clocks: [MeetingChannel: ChannelClock] = [:]
    private var aligner: DualChannelAligner
    private var anchorNanoseconds: UInt64 = 0
    private var anchorFrame = 0
    private var failure: Failure?
    private var gaps: [MeetingGap] = []
    private var downSince: [MeetingChannel: (frame: Int, reason: MeetingGap.Reason)] = [:]
    private var nextDiskCheckFrame = MeetingDiskPolicy.checkEveryFrames
    private var levelWindow = MeetingCapture.Levels.silent
    private var levelWindowFrames = 0

    // Read from any thread.
    private let lock = NSLock()
    private var publishedLevels = MeetingCapture.Levels.silent
    private var channelHealth: [MeetingChannel: MeetingCapture.ChannelHealth] = [:]

    init(
        writer: MeetingWriter,
        activeChannels: Set<MeetingChannel>,
        segmentParameters: MeetingSegmentPolicy.Parameters?,
        onLevels: @escaping @Sendable (MeetingCapture.Levels) -> Void,
        onSegment: @escaping @Sendable (MeetingSegmentRef) -> Void,
        freeBytes: @escaping @Sendable () -> Int64?,
        audioSink: (any MeetingAudioBlockSink)?
    ) {
        self.writer = writer
        self.activeChannels = activeChannels
        self.onLevels = onLevels
        self.onSegment = onSegment
        freeBytesQuery = freeBytes
        self.audioSink = audioSink
        aligner = DualChannelAligner(activeChannels: activeChannels)
        queue.setSpecific(key: queueKey, value: ())
        for channel in activeChannels {
            policies[channel] = MeetingSegmentPolicy(
                channel: channel,
                parameters: segmentParameters ?? .capture(channel: channel)
            )
        }
    }

    var audioURL: URL { writer.audioURL }
    var frameCount: Int { writer.frameCount }

    func microphoneUIDs(in frames: Range<Int>) -> Set<String?> {
        func read() -> Set<String?> {
            var result = Set<String?>()
            for input in inputs where input.frames.overlaps(frames) { result.insert(input.uid) }
            return result
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil { return read() }
        return queue.sync { read() }
    }

    private func rememberInput(_ uid: String?, start: Int, count: Int) {
        let lower = max(start, aligner.emittedFrames)
        let upper = start + count
        guard lower < upper else { return }
        if let last = inputs.last, last.uid == uid, lower == last.frames.upperBound {
            inputs[inputs.count - 1].frames = last.frames.lowerBound..<upper
        } else {
            inputs.append((uid, lower..<upper))
        }
    }

    /// Sample in input order only when the audience changes. A callback
    /// already on this queue can read the cursor directly.
    var recordedThrough: Int {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return aligner.newestFrameSeen }
        return queue.sync { aligner.newestFrameSeen }
    }

    var levels: MeetingCapture.Levels {
        lock.lock()
        defer { lock.unlock() }
        return publishedLevels
    }

    func health(of channel: MeetingChannel) -> MeetingCapture.ChannelHealth {
        lock.lock()
        defer { lock.unlock() }
        return channelHealth[channel] ?? .none
    }

    func freeBytes() -> Int64? { freeBytesQuery() }

    /// Why nothing is written any more, if something went wrong.
    var stoppedBy: Failure? { queue.sync { failure } }

    func open() throws {
        try writer.open()
    }

    /// Close descriptors after an open failure without attempting to publish
    /// an incomplete recording.
    func abandon() {
        queue.sync { writer.abandon() }
    }

    /// Set "now" to be the frame after the last one written. Called at start
    /// and at every resume, so the timeline is recording time.
    func anchor() {
        let now = UInt64(AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1_000_000_000)
        queue.sync {
            anchorNanoseconds = now
            anchorFrame = writer.frameCount
            for channel in MeetingChannel.allCases {
                clocks[channel] = ChannelClock(startFrame: writer.frameCount)
            }
            aligner.reset(toFrame: writer.frameCount)
            crossTalk.reset()
            heldMicrophone = []
            heldMicrophoneFrames = 0
            audioSink?.anchor(hostNanoseconds: now, frame: writer.frameCount)
        }
    }

    /// Let the queue run dry before a pause, so nothing arrives after the
    /// sources have been told to stop.
    func settle() {
        queue.sync {
            if failure == nil, let emission = aligner.flush() { write(emission) }
            flushSegments()
        }
    }

    func ingest(_ channel: MeetingChannel, _ block: MeetingAudioBlock) {
        queue.async { [self] in
            guard failure == nil else { return }
            let peak = block.samples.reduce(0) { max($0, abs($1)) }
            // The silent clock used for a video-only take is a timeline
            // source, not a microphone buffer. Do not report synthetic
            // silence as hardware health evidence.
            if activeChannels.contains(channel) {
                noteHealth(channel, peak: peak)
            }
            let hostFrame: Int? = block.hostNanoseconds.map { ns in
                let elapsed = Double(Int64(bitPattern: ns &- anchorNanoseconds)) / 1_000_000_000
                return anchorFrame + Int((elapsed * Double(MeetingWriter.sampleRate)).rounded())
            }
            // The defaulting subscript mutates in place, so this is one
            // placement, on the stored clock.
            let placement = clocks[channel, default: ChannelClock()]
                .place(hostFrame: hostFrame, sampleCount: block.samples.count)
            closeGapIfDown(channel)
            if channel == .microphone, activeChannels == [.microphone] {
                rememberInput(block.inputUID, start: placement.startFrame, count: block.samples.count)
            }
            aligner.ingest(channel: channel, startFrame: placement.startFrame, samples: block.samples)
            if let emission = aligner.drain() { write(emission) }
            accumulateLevels(channel, peak: peak, frames: block.samples.count)
        }
    }

    func markDown(_ channel: MeetingChannel, reason: MeetingGap.Reason) {
        queue.async { [self] in
            guard downSince[channel] == nil else { return }
            downSince[channel] = (writer.frameCount, reason)
        }
    }

    func finish() -> Result {
        queue.sync {
            // A writer that already failed is not written to again: the
            // flush would only re-raise the same failure.
            if failure == nil, let emission = aligner.flush() { write(emission) }
            flushSegments()
            for (channel, down) in downSince {
                gaps.append(MeetingGap(
                    channel: channel,
                    start: seconds(down.frame),
                    end: seconds(writer.frameCount),
                    reason: down.reason
                ))
            }
            downSince = [:]
            var writeError: MeetingWriter.Failure?
            do {
                try writer.finish()
            } catch let failure as MeetingWriter.Failure {
                writeError = failure
            } catch {
                writeError = .writeFailed(String(describing: error))
            }
            return Result(frameCount: writer.frameCount, gaps: gaps, error: writeError)
        }
    }

    // MARK: - On the queue

    private func write(_ emission: DualChannelAligner.Emission) {
        let startFrame = writer.frameCount
        do {
            try writer.append(microphone: emission.microphone, system: emission.system)
        } catch {
            stop(for: .write(String(describing: error)))
            return
        }
        audioSink?.receive(
            microphone: emission.microphone,
            system: emission.system,
            startFrame: startFrame
        )
        // Only after the append: a segment must never name frames that are
        // not on disk yet.
        //
        // With both sides recorded, the speakers leak into the microphone;
        // a block where the system side is clearly the louder one is not the
        // person speaking, and the microphone segmenter is told silence for
        // it. The file keeps the audio either way.
        let microphoneIsEcho = activeChannels.contains(.system)
            && crossTalk.classify(microphone: emission.microphone, system: emission.system).isEcho
        for channel in activeChannels {
            let samples = channel == .microphone ? emission.microphone : emission.system
            let peak = samples.reduce(0) { max($0, abs($1)) }
            if channel == .microphone, activeChannels.contains(.system) {
                holdMicrophone(peak: peak, count: samples.count, isEcho: microphoneIsEcho)
            } else if let segment = policies[channel]?.observe(peak: peak, count: samples.count) {
                onSegment(segment)
            }
        }
        if writer.frameCount >= nextDiskCheckFrame {
            nextDiskCheckFrame = writer.frameCount + MeetingDiskPolicy.checkEveryFrames
            if let free = freeBytesQuery(), MeetingDiskPolicy.mustStop(freeBytes: free) {
                stop(for: .diskFull)
            }
        }
    }

    private func stop(for failure: Failure) {
        self.failure = failure
        onDiskOrWriteFailure?(failure)
    }

    private func flushSegments() {
        releaseMicrophone(keeping: 0)
        for channel in activeChannels {
            if let tail = policies[channel]?.flush() { onSegment(tail) }
        }
    }

    /// Microphone frames wait a fifth of a second before reaching the
    /// segmenter. The gate decides over a window and its decision belongs to
    /// the whole window, but blocks arrive a few milliseconds at a time and
    /// the first of a remote sentence are judged before there is anything
    /// to match against. Held back, they are still here to be told silence
    /// when the match arrives; released too soon, one of them is enough for
    /// the segmenter to bring the sentence back as a paragraph. Frames reach
    /// the segmenter in order and in full; only later.
    static let microphoneLookaheadFrames = 3_200

    private func holdMicrophone(peak: Float, count: Int, isEcho: Bool) {
        heldMicrophone.append((peak: isEcho ? 0 : peak, count: count))
        heldMicrophoneFrames += count
        if isEcho {
            for index in heldMicrophone.indices { heldMicrophone[index].peak = 0 }
        }
        releaseMicrophone(keeping: Self.microphoneLookaheadFrames)
    }

    private func releaseMicrophone(keeping lookahead: Int) {
        while let first = heldMicrophone.first, heldMicrophoneFrames - first.count >= lookahead {
            heldMicrophone.removeFirst()
            heldMicrophoneFrames -= first.count
            let peak = crossTalk.mayBelong(peak: first.peak) ? first.peak : 0
            if let segment = policies[.microphone]?.observe(peak: peak, count: first.count) {
                onSegment(segment)
            }
        }
    }

    private func closeGapIfDown(_ channel: MeetingChannel) {
        guard let down = downSince.removeValue(forKey: channel) else { return }
        gaps.append(MeetingGap(
            channel: channel,
            start: seconds(down.frame),
            end: seconds(writer.frameCount),
            reason: down.reason
        ))
    }

    private func seconds(_ frame: Int) -> TimeInterval {
        Double(frame) / Double(MeetingWriter.sampleRate)
    }

    private func noteHealth(_ channel: MeetingChannel, peak: Float) {
        let now = ContinuousClock.now
        lock.lock()
        var health = channelHealth[channel] ?? .none
        health.everDeliveredBuffers = true
        health.lastBlockAt = now
        if peak > 0 {
            health.lastNonZeroAt = now
        }
        if peak >= MeetingCapture.audibleThreshold {
            health.everDeliveredAudio = true
            health.lastAudibleAt = now
        }
        channelHealth[channel] = health
        lock.unlock()
    }

    /// Publish the loudest sample per channel about ten times a second.
    private func accumulateLevels(_ channel: MeetingChannel, peak: Float, frames: Int) {
        switch channel {
        case .microphone: levelWindow.microphone = max(levelWindow.microphone, peak)
        case .system: levelWindow.system = max(levelWindow.system, peak)
        }
        levelWindowFrames += frames
        guard levelWindowFrames >= PeakFile.defaultFramesPerBucket else { return }
        let published = levelWindow
        levelWindow = .silent
        levelWindowFrames = 0
        lock.lock()
        publishedLevels = published
        lock.unlock()
        onLevels(published)
    }
}
