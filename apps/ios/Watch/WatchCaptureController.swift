import AVFoundation
import Foundation
import Observation

/// Pending offline clip recorded on Apple Watch awaiting iPhone transfer.
public struct WatchPendingClip: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let fileName: String
    public let recordedAt: Date
    public let durationSeconds: TimeInterval
    public let flaggedOffsets: [TimeInterval]

    public init(
        id: UUID = UUID(),
        fileName: String,
        recordedAt: Date = Date(),
        durationSeconds: TimeInterval,
        flaggedOffsets: [TimeInterval] = []
    ) {
        self.id = id
        self.fileName = fileName
        self.recordedAt = recordedAt
        self.durationSeconds = max(0, durationSeconds)
        self.flaggedOffsets = flaggedOffsets
    }
}

#if os(watchOS)
/// Standalone offline AAC recorder for Apple Watch.
/// Prefers the built-in Watch microphone, writes compact 24 kHz mono AAC (`.m4a`)
/// directly to local Watch storage, tracks timestamped flags, and hands completed
/// clips to `WatchTransferBridge` when iPhone is back in range.
@MainActor
@Observable
final class WatchCaptureController {
    static let shared = WatchCaptureController()

    private(set) var isRecording = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var flagCount = 0
    private(set) var pendingTransferCount = 0
    private(set) var statusLine = "Ready offline"

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var activeClipID: UUID?
    @ObservationIgnored private var activeFileURL: URL?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var activeFlags: [TimeInterval] = []
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private let bridge = WatchTransferBridge()

    private init() {
        bridge.onPendingCountChanged = { [weak self] count in
            self?.pendingTransferCount = count
        }
    }

    var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    func activateTransfer() {
        bridge.activate()
        pendingTransferCount = bridge.pendingCount
    }

    func toggleRecording() async {
        if isRecording {
            stopRecording()
        } else {
            await startRecording()
        }
    }

    func startRecording() async {
        guard !isRecording else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            statusLine = "Allow Mic"
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.allowBluetoothA2DP])
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtIn)
            }
            try session.setActive(true)
        } catch {
            statusLine = "Mic busy"
            return
        }

        let id = UUID()
        let folder = bridge.storageDirectory
        let fileURL = folder.appending(path: "\(id.uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: 48_000,
        ]

        do {
            let rec = try AVAudioRecorder(url: fileURL, settings: settings)
            rec.prepareToRecord()
            guard rec.record() else {
                statusLine = "Could not record"
                return
            }
            recorder = rec
            activeClipID = id
            activeFileURL = fileURL
            startedAt = .now
            activeFlags = []
            flagCount = 0
            elapsedSeconds = 0
            isRecording = true
            statusLine = "Listening"
            startTimer()
        } catch {
            statusLine = "Mic error"
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func dropFlag() {
        guard isRecording, let startedAt else { return }
        let offset = max(0, Date.now.timeIntervalSince(startedAt))
        activeFlags.append(offset)
        flagCount = activeFlags.count
    }

    func stopRecording() {
        guard isRecording, let recorder, let clipID = activeClipID, let url = activeFileURL else { return }
        timerTask?.cancel()
        timerTask = nil
        let duration = max(elapsedSeconds, recorder.currentTime)
        recorder.stop()
        self.recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        guard duration >= 0.5 else {
            try? FileManager.default.removeItem(at: url)
            statusLine = "Too short"
            return
        }

        let clip = WatchPendingClip(
            id: clipID,
            fileName: url.lastPathComponent,
            recordedAt: startedAt ?? .now,
            durationSeconds: duration,
            flaggedOffsets: activeFlags
        )
        bridge.enqueue(clip)
        pendingTransferCount = bridge.pendingCount
        statusLine = "Saved · Syncing"
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording, let startedAt = self.startedAt else { return }
                self.elapsedSeconds = max(0, Date.now.timeIntervalSince(startedAt))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}
#endif
