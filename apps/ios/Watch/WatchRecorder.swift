import AVFoundation

/// The microphone of the watch, written to a file as it is heard.
@MainActor
final class WatchRecorder: NSObject {
    /// The system ended the recording: a call came, or the microphone went
    /// away. What was heard until then is in the file.
    var onEnd: (() -> Void)?

    /// The session is switched here, because it takes as long as the
    /// microphone takes to open, and the page would stand still for it. In
    /// line, so the end of one recording never closes the microphone of the next.
    private static let line = DispatchQueue(label: "is.waiwai.dictation.watch.session", qos: .userInitiated)

    private var recorder: AVAudioRecorder?
    private var observer: (any NSObjectProtocol)?

    enum Failure: Error { case notAllowed, didNotStart }

    #if DEBUG
    /// `-replay <file.aac>`: that file takes the place of the microphone, so
    /// that a test in the simulator never listens to the room.
    private let replay = UserDefaults.standard.string(forKey: "replay").map { URL(filePath: $0) }
    private var replaying = false
    #endif

    func start(to url: URL) async throws {
        #if DEBUG
        if let replay {
            do { try FileManager.default.copyItem(at: replay, to: url) } catch { throw Failure.didNotStart }
            replaying = true
            return
        }
        #endif
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.notAllowed }
        do {
            try await Self.openSession()
            // Speech, small enough to reach the iPhone quickly: a minute is
            // about 0.25 MB.
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ])
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw Failure.didNotStart }
            self.recorder = recorder
        } catch {
            try? FileManager.default.removeItem(at: url)
            Self.closeSession()
            throw Failure.didNotStart
        }
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init) == .began
            guard began else { return }
            MainActor.assumeIsolated { self?.onEnd?() }
        }
    }

    private static func openSession() async throws {
        try await withCheckedThrowingContinuation { (opened: CheckedContinuation<Void, any Error>) in
            line.async {
                opened.resume(with: Result {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.record, mode: .default)
                    // Otherwise the tap on the wrist that says "now" is not felt.
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                    try session.setActive(true)
                })
            }
        }
    }

    private static func closeSession() {
        line.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Closes the file, and has closed it when it returns.
    func stop() {
        #if DEBUG
        replaying = false
        #endif
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        Self.closeSession()
    }

    /// The average power now, for the wind over the reeds.
    func decibels() -> Double {
        #if DEBUG
        if replaying { return -40 + 24 * abs(sin(Date.now.timeIntervalSinceReferenceDate * 2.3)) }
        #endif
        guard let recorder else { return -.infinity }
        recorder.updateMeters()
        return Double(recorder.averagePower(forChannel: 0))
    }
}

extension WatchRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_: AVAudioRecorder, successfully _: Bool) {
        Task { @MainActor in self.onEnd?() }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_: AVAudioRecorder, error _: (any Error)?) {
        Task { @MainActor in self.onEnd?() }
    }
}
