import Foundation

/// Shows the words of a running take while the person still talks.
///
/// It listens beside `StreamedSegmentRecognizer` and never stands in its way.
/// Two things give it words: what that type recognizes at the pauses anyway,
/// which costs nothing more, and looks, recognitions of the last few seconds
/// made only to be read (`LiveLooks` says when). `CalmWords` puts both down.
///
/// **The take does not know about it.** Nothing here reaches the text that is
/// inserted, a look gives way as soon as a pause, a piece or the end of the
/// take needs the engine, and a look that fails is only a look less.
public final class LiveWords: @unchecked Sendable {
    /// Where the words come from.
    ///
    /// Voice Lock has no place here: with it on there is no source at all. A
    /// voice can be told apart well enough for a finished take, but not for a
    /// word half a second old. Any rule that let no stranger's word through
    /// left out a third or more of the person's own, and none could promise it.
    public struct Source: Sendable {
        /// Recognizes audio only to show it. Cancelling the task stops it.
        public typealias Look = @Sendable (_ samples: [Float]) async throws -> ASRResult

        /// When to look; nil when only the pauses may give words.
        public var looks: LiveLooks.Parameters?
        public var look: Look

        public init(looks: LiveLooks.Parameters?, look: @escaping Look) {
            self.looks = looks
            self.look = look
        }
    }

    private static let sampleRate = 16_000.0

    private let source: Source
    private let show: @MainActor @Sendable (String) -> Void
    private let lock = NSLock()
    /// Everything that puts words down, one thing at a time and in order.
    private var tail: Task<Void, Never>?
    private var look: Task<Void, Never>?
    private var words = CalmWords()
    private var stopped = false

    public init(
        source: Source,
        show: @escaping @MainActor @Sendable (String) -> Void
    ) {
        self.source = source
        self.show = show
    }

    /// The same events the recognizer of the take gets, just before it.
    public func submit(_ event: LiveSegmentEvent) {
        switch event {
        case let .look(samples, baseOffset):
            startLook(samples, baseOffset: baseOffset)
        case .commit, .commitOverlapped, .startSpeculative:
            // The engine is needed for the take itself.
            lock.withLock { look }?.cancel()
        case .cancelSpeculative, .unbroken, .joined:
            break
        }
    }

    /// The take recognized a stretch of its audio for itself: a pause or a piece.
    public func heard(_ result: ASRResult, in samples: [Float], baseOffset: Int) {
        lock.withLock {
            guard !stopped else { return }
            let previous = tail
            tail = Task { [weak self] in
                await previous?.value
                await self?.putDown(result.words, in: samples, baseOffset: baseOffset, cut: false)
            }
        }
    }

    /// The key is up, or the take was thrown away: nothing more is shown.
    public func stop() {
        let running: [Task<Void, Never>?] = lock.withLock {
            stopped = true
            return [look, tail]
        }
        running.forEach { $0?.cancel() }
    }

    /// Waits until everything heard so far is put down. For tests.
    func idle() async { await lock.withLock { tail }?.value }

    private func startLook(_ samples: [Float], baseOffset: Int) {
        lock.withLock {
            // A Mac that has not finished the last look gets no second one.
            guard !stopped, look == nil else { return }
            let previous = tail
            let task = Task { [weak self, source] in
                await previous?.value
                if !Task.isCancelled,
                   let result = try? await source.look(samples),
                   !Task.isCancelled {
                    await self?.putDown(result.words, in: samples, baseOffset: baseOffset, cut: true)
                }
                self?.endLook()
            }
            look = task
            tail = task
        }
    }

    private func endLook() { lock.withLock { look = nil } }

    private func putDown(_ heard: [ASRResult.Word], in samples: [Float], baseOffset: Int, cut: Bool) async {
        let start = Double(baseOffset) / Self.sampleRate
        let end = start + Double(samples.count) / Self.sampleRate
        let text: String? = lock.withLock {
            guard !stopped, words.hear(heard.map { $0.moved(by: start) }, cut: cut ? end : nil) else { return nil }
            return words.text
        }
        guard let text else { return }
        await MainActor.run {
            guard !lock.withLock({ stopped }) else { return }
            show(text)
        }
    }
}

extension ASRResult.Word {
    /// The same word on a clock that began `seconds` earlier.
    func moved(by seconds: TimeInterval) -> Self {
        .init(text: text, start: start + seconds, end: end + seconds, confidence: confidence)
    }
}
