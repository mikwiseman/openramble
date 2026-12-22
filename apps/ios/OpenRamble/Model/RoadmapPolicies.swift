import AVFoundation
import DictationCore
import Foundation
import LocalASR
import os

// MARK: - #4 AirPods Built-In Mic Override & Music Ducking

/// Pure iOS `AVAudioSession` routing plan bridging `AudioRoutingPolicy` and
/// `MediaAutoPausePolicy` to iOS session options without hardware side effects.
struct IOSAudioRoutePlan: Equatable, Sendable {
    let routingDecision: AudioRoutingDecision
    let sessionOptions: AVAudioSession.CategoryOptions
    let outputRoute: MediaOutputRoute
}

enum IOSAudioRoutePlanner {
    static func plan(
        preferBuiltInMicOverAirPods: Bool,
        duckBackgroundAudio: Bool,
        availableInputs: [AudioDeviceDescriptor],
        activeOutput: AudioDeviceDescriptor?
    ) -> IOSAudioRoutePlan {
        let policy = AudioRoutingPolicy(
            protectBluetoothA2DP: preferBuiltInMicOverAirPods,
            preferExternalMicOverBuiltIn: false
        )
        let decision = policy.selectInput(
            availableInputs: availableInputs,
            activeOutput: activeOutput
        )

        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker]
        if preferBuiltInMicOverAirPods {
            // Keep AirPods in crisp stereo A2DP playback and avoid dropping into
            // narrowband windy HFP SCO when built-in iPhone mic is preferred.
            options.insert(.allowBluetoothA2DP)
        } else {
            options.insert(.allowBluetoothHFP)
            options.insert(.allowBluetoothA2DP)
        }
        if duckBackgroundAudio {
            options.insert(.duckOthers)
        }

        let mediaRoute: MediaOutputRoute
        switch activeOutput?.transport {
        case .bluetoothA2DP, .bluetoothHFP:
            mediaRoute = .bluetooth
        case .wiredJack:
            mediaRoute = .wired
        case .builtIn, .none:
            mediaRoute = .speakers
        default:
            mediaRoute = .other
        }

        return IOSAudioRoutePlan(
            routingDecision: decision,
            sessionOptions: options,
            outputRoute: mediaRoute
        )
    }

    /// The switch chooses between the phone's microphone and the AirPods. A
    /// microphone the person plugged in, a headset or a lavalier, is their
    /// choice and stays.
    static func usesPhoneMicrophone(
        preferBuiltInMicOverAirPods: Bool,
        inputs: [AudioDeviceDescriptor]
    ) -> Bool {
        preferBuiltInMicOverAirPods
            && !inputs.contains { $0.transport == .usb || $0.transport == .wiredJack }
            && inputs.contains { $0.isBuiltIn || $0.transport == .builtIn }
    }

    static func descriptor(for port: AVAudioSessionPortDescription, isDefault: Bool = false, isOutput: Bool = false) -> AudioDeviceDescriptor {
        let transport: AudioDeviceTransport
        switch port.portType {
        case .builtInMic, .builtInReceiver, .builtInSpeaker:
            transport = .builtIn
        case .bluetoothHFP:
            transport = .bluetoothHFP
        case .bluetoothA2DP, .bluetoothLE:
            transport = .bluetoothA2DP
        case .headphones, .headsetMic, .lineIn, .lineOut:
            transport = .wiredJack
        case .usbAudio:
            transport = .usb
        case .airPlay:
            transport = .airPlay
        default:
            transport = .other
        }
        return AudioDeviceDescriptor(
            id: port.uid,
            transport: transport,
            isDefault: isDefault,
            isBuiltIn: transport == .builtIn,
            hasInput: !isOutput,
            hasOutput: isOutput
        )
    }
}

// MARK: - #5 True Whisper Mode

/// Applies `WhisperGainProcessor` (`WhisperCalibration.whisper`) cleanly before recognition.
enum WhisperAudioPreprocessor {
    static func apply(
        _ samples: [Float],
        enabled: Bool
    ) -> (samples: [Float], report: WhisperProcessingReport) {
        guard enabled else {
            let decision = WhisperCalibration.GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: false,
                hasSpeech: !samples.isEmpty,
                estimatedSpeechDBFS: -30,
                estimatedNoiseFloorDBFS: -60
            )
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
            return (
                samples,
                WhisperProcessingReport(
                    calibrationMode: .standard,
                    decision: decision,
                    peakBefore: peak,
                    peakAfter: peak,
                    softLimitedSampleCount: 0
                )
            )
        }
        return WhisperGainProcessor.process(samples, calibration: .whisper)
    }
}

// MARK: - #14 Hybrid Meeting Notepad Blender

enum HybridTakeBlender {
    /// Builds timed utterances from a take's diarization segments (or sentence chunks
    /// when single-speaker) and weaves them with manual bullets & moment flags.
    static func blend(take: Take, timedWords: [TimedWord]) -> HybridMeetingNotesBlender.BlendedNotes {
        let utterances = buildUtterances(for: take, timedWords: timedWords)
        return HybridMeetingNotesBlender.blend(
            manualBullets: take.manualNotes ?? [],
            flags: take.momentFlags ?? [],
            utterances: utterances
        )
    }

    private static func buildUtterances(for take: Take, timedWords: [TimedWord]) -> [MeetingUtterance] {
        if let segments = take.speakerSegments, !segments.isEmpty, !timedWords.isEmpty {
            var utterances: [MeetingUtterance] = []
            var activeSpeaker: String?
            var start = 0.0
            var end = 0.0
            var words: [String] = []

            for word in timedWords {
                let speaker = SpeakerClustering.speaker(
                    for: word.start..<max(word.start, word.end),
                    in: segments
                ) ?? activeSpeaker ?? "Speaker 1"
                if let prev = activeSpeaker, prev != speaker, !words.isEmpty {
                    utterances.append(MeetingUtterance(
                        channel: .microphone,
                        start: start,
                        end: max(start, end),
                        text: words.joined(separator: " "),
                        speakerID: prev
                    ))
                    words = []
                    start = word.start
                } else if words.isEmpty {
                    start = word.start
                }
                activeSpeaker = speaker
                end = max(end, word.end)
                words.append(word.text)
            }
            if let prev = activeSpeaker, !words.isEmpty {
                utterances.append(MeetingUtterance(
                    channel: .microphone,
                    start: start,
                    end: max(start, end),
                    text: words.joined(separator: " "),
                    speakerID: prev
                ))
            }
            if !utterances.isEmpty { return utterances }
        }

        if !timedWords.isEmpty {
            // Group timed words into ~10s utterance windows so flags & timestamped notes align cleanly.
            var utterances: [MeetingUtterance] = []
            var start = timedWords[0].start
            var end = timedWords[0].end
            var buffer: [String] = []
            for word in timedWords {
                if !buffer.isEmpty && (word.start - start >= 10.0) {
                    utterances.append(MeetingUtterance(
                        channel: .microphone,
                        start: start,
                        end: max(start, end),
                        text: buffer.joined(separator: " ")
                    ))
                    buffer = []
                    start = word.start
                }
                buffer.append(word.text)
                end = max(end, word.end)
            }
            if !buffer.isEmpty {
                utterances.append(MeetingUtterance(
                    channel: .microphone,
                    start: start,
                    end: max(start, end),
                    text: buffer.joined(separator: " ")
                ))
            }
            return utterances
        }

        let trimmed = take.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return [
            MeetingUtterance(
                channel: .microphone,
                start: 0,
                end: max(1, take.duration),
                text: trimmed
            )
        ]
    }
}

// MARK: - #18 Apple Watch Transfer Metadata

/// Strictly local transfer metadata accompanying an offline Watch AAC recording.
struct WatchTransferMetadata: Codable, Sendable, Equatable {
    let clipID: UUID
    let recordedAt: Date
    let durationSeconds: TimeInterval
    let flaggedOffsets: [TimeInterval]

    init(
        clipID: UUID = UUID(),
        recordedAt: Date = Date(),
        durationSeconds: TimeInterval = 0,
        flaggedOffsets: [TimeInterval] = []
    ) {
        self.clipID = clipID
        self.recordedAt = recordedAt
        self.durationSeconds = max(0, durationSeconds)
        self.flaggedOffsets = flaggedOffsets
    }

    var userInfo: [String: Any] {
        [
            "clipID": clipID.uuidString,
            "recordedAt": recordedAt.timeIntervalSince1970,
            "durationSeconds": durationSeconds,
            "flaggedOffsets": flaggedOffsets,
        ]
    }

    static func from(userInfo: [String: Any]?) -> WatchTransferMetadata {
        let id = (userInfo?["clipID"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
        let recordedAt = (userInfo?["recordedAt"] as? TimeInterval).map(Date.init(timeIntervalSince1970:)) ?? Date()
        let duration = (userInfo?["durationSeconds"] as? TimeInterval) ?? 0
        let flags = (userInfo?["flaggedOffsets"] as? [TimeInterval]) ?? []
        return WatchTransferMetadata(
            clipID: id,
            recordedAt: recordedAt,
            durationSeconds: duration,
            flaggedOffsets: flags
        )
    }
}

// MARK: - #19 Share Extension Inline Transcription Policy

/// Pure routing policy for the iOS Share Extension inline voice-note reader.
enum ShareTranscriptionPolicy {
    enum Route: Equatable, Sendable {
        case transcribeInline(maxSegmentSeconds: Int)
        case openContainingApp
    }

    static let supportedAudioExtensions: Set<String> = [
        "ogg", "opus", "oga", "m4a", "mp4", "wav", "mp3", "caf", "flac", "aac", "mov", "m4v", "3gp", "qta", "aiff", "aif"
    ]

    static func isSupportedAudioExtension(_ ext: String) -> Bool {
        let clean = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return supportedAudioExtensions.contains(clean)
    }

    private static let megabyte = 1_048_576
    private static let fullWindowHeadroom = 92 * megabyte
    private static let shortWindowHeadroom = 59 * megabyte

    static func route(modelReady: Bool, headroomBytes: Int) -> Route {
        guard modelReady else { return .openContainingApp }
        if headroomBytes == 0 || headroomBytes >= fullWindowHeadroom {
            return .transcribeInline(maxSegmentSeconds: 20)
        }
        if headroomBytes >= shortWindowHeadroom {
            return .transcribeInline(maxSegmentSeconds: 8)
        }
        return .openContainingApp
    }
}

/// Thread-safe lifecycle coordinator for the iOS Share Extension so both
/// `viewDidDisappear` and `deinit` (interactive swipe-down dismissal without
/// tapping Save) deterministically cancel in-flight work, delete unsaved staged
/// files from `SharedImports`, and release/unload the local speech engine.
final class ShareSessionCleanup: Sendable {
    private struct State: Sendable {
        var stagedURLs: [URL] = []
        var savedToLibrary = false
        var isDismissed = false
        var resourcesReleased = false
        var activeTask: Task<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onReleaseResources: @Sendable () -> Void

    init(onReleaseResources: @escaping @Sendable () -> Void) {
        self.onReleaseResources = onReleaseResources
    }

    deinit {
        cleanupOnDismiss()
    }

    var isDismissed: Bool {
        state.withLock { $0.isDismissed }
    }

    var isSavedToLibrary: Bool {
        state.withLock { $0.savedToLibrary }
    }

    func setActiveTask(_ task: Task<Void, Never>?) {
        let shouldCancel = state.withLock { state -> Bool in
            if state.isDismissed {
                return true
            }
            state.activeTask = task
            return false
        }
        if shouldCancel {
            task?.cancel()
        }
    }

    /// Registers a file staged into `SharedImports`. If the extension was already
    /// dismissed without saving, removes the late-arriving file immediately and
    /// returns `false`.
    @discardableResult
    func registerStagedURL(_ url: URL) -> Bool {
        let accepted = state.withLock { state -> Bool in
            if state.isDismissed && !state.savedToLibrary {
                return false
            }
            state.stagedURLs.append(url)
            return true
        }
        if !accepted {
            try? FileManager.default.removeItem(at: url)
        }
        return accepted
    }

    func markSavedToLibrary() {
        state.withLock { state in
            state.savedToLibrary = true
        }
    }

    /// Idempotent cleanup executed from Done, `viewDidDisappear`, and `deinit`.
    /// Cancels in-flight transcription, deletes any unsaved staged files from
    /// `SharedImports`, and triggers engine unload once.
    func cleanupOnDismiss() {
        let (task, urlsToDelete, shouldRelease) = state.withLock { state -> (Task<Void, Never>?, [URL], Bool) in
            state.isDismissed = true
            let task = state.activeTask
            state.activeTask = nil
            let urls: [URL]
            if state.savedToLibrary {
                urls = []
            } else {
                urls = state.stagedURLs
                state.stagedURLs = []
            }
            let release = !state.resourcesReleased
            state.resourcesReleased = true
            return (task, urls, release)
        }
        task?.cancel()
        for url in urlsToDelete {
            try? FileManager.default.removeItem(at: url)
        }
        if shouldRelease {
            onReleaseResources()
        }
    }
}
