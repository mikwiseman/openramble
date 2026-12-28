import DictationCore
import Foundation
import ORE

/// `OreSecondEar` with the lesson that taught it the person's voice: what
/// `LeadingEar` lets write a take in noise.
///
/// The lesson is a small file beside the second recognizer's own. It is neither
/// shipped, downloaded nor offered: whoever tries it puts it there. The engine
/// checks its sum, and that it was made for the file that is open.
///
/// It reads with the same open file and on the same queue as `OreSecondEar`,
/// whose own readings know nothing of it. `read` gives nothing when anything is
/// wrong, and then a take is written as on a Mac without a lesson.
public final class OreLeadingEar: @unchecked Sendable {
    /// Not the name the engine looks for by itself (that of the model with
    /// another ending): a damaged file of that name keeps the second recognizer
    /// from opening at all.
    public static let lesson = "lesson.orearlk"

    private let ear: OreSecondEar
    public let file: URL
    // On the queue of `ear` only.
    /// What the lesson was attached to, and the file as it was then.
    private weak var taught: OreSecondEar.Open?
    private var checked: SecondEarFileStamp?
    /// The file as it was when the engine found it wrong for the model.
    private var refused: SecondEarFileStamp?
    /// Single-piece taught words computed while Voice 5.1 ran its CPU decoder
    /// (or while `SecondEar.respell` ran in a quiet room).
    private var preRunCache: (fingerprint: OreAudioFingerprint, voice: LeadingEarSource.Voice, words: [ASRResult.Word])?
    /// Cross-thread state for cancelling or matching an in-flight taught pre-run.
    private let preLock = NSLock()
    private var activePreStop: OreSecondEar.Stop?
    private var activePreKey: (fingerprint: OreAudioFingerprint, voice: LeadingEarSource.Voice)?
    private var bridgeRefused: SecondEarFileStamp?

    public init(_ ear: OreSecondEar) {
        self.ear = ear
        file = ear.file.deletingLastPathComponent().appending(path: Self.lesson, directoryHint: .notDirectory)
        ear.attachLeading(.init(
            isReady: { [weak self] in self?.isBridgeReady ?? false },
            schedulePreRun: { [weak self] samples, voice, fp in
                self?.schedulePreRun(samples, voice: voice, fingerprint: fp)
            },
            cancelPreWork: { [weak self] in self?.cancelActivePreRun() },
            clearCacheOnQueue: { [weak self] in self?.preRunCache = nil }
        ))
    }

    deinit {
        cancelActivePreRun()
        ear.attachLeading(nil)
    }

    /// Whether there is a lesson at all. Whether it is the right one shows when it is read.
    public var isHere: Bool { SecondEarFileStamp(of: file) != nil }

    private var isBridgeReady: Bool {
        guard let stamp = SecondEarFileStamp(of: file) else { return false }
        return preLock.withLock { bridgeRefused != stamp }
    }

    private func cancelActivePreRun() {
        let stop = preLock.withLock { () -> OreSecondEar.Stop? in
            let s = activePreStop
            activePreStop = nil
            activePreKey = nil
            return s
        }
        stop?.now()
    }

    private func schedulePreRun(
        _ samples: [Float], voice: LeadingEarSource.Voice, fingerprint: OreAudioFingerprint
    ) {
        guard !samples.isEmpty, samples.count <= Int(Int32.max) else { return }
        let stop = OreSecondEar.Stop()
        let prev = preLock.withLock { () -> OreSecondEar.Stop? in
            let old = activePreStop
            activePreStop = stop
            activePreKey = (fingerprint, voice)
            return old
        }
        prev?.now()
        ear.queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.preLock.withLock {
                    if self.activePreStop === stop {
                        self.activePreStop = nil
                        self.activePreKey = nil
                    }
                }
            }
            self.preRunCache = nil
            guard !stop.isAsked else { return }
            if let heard = self.words(in: samples, [0..<samples.count], voice, until: stop),
               let firstPiece = heard.first {
                self.preRunCache = (fingerprint, voice, firstPiece)
            }
        }
    }

    /// Attaches the lesson while the person speaks.
    public func prepare() {
        ear.queue.async { [self] in
            if isHere, let open = ear.opened() { _ = isTaught(open) }
        }
    }

    /// The person's words in each of `pieces`, with times of the whole take.
    /// It stops soon after its task is cancelled.
    public func read(
        _ samples: [Float], pieces: [Range<Int>], voice: LeadingEarSource.Voice
    ) async -> [[ASRResult.Word]]? {
        let stop = OreSecondEar.Stop()
        // Any untaught reading that may be under way is not the one this take needs.
        ear.cancelActivePreRun()
        // Keep an in-flight taught pre-run if it is already computing this exact
        // single-piece take; otherwise abort it immediately so we don't wait.
        let isSingleWhole = pieces.count == 1 && pieces[0] == 0..<samples.count
        let matchesInFlight = isSingleWhole && preLock.withLock {
            guard let key = activePreKey else { return false }
            return key.voice == voice && key.fingerprint.matches(samples)
        }
        if !matchesInFlight {
            cancelActivePreRun()
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                ear.queue.async { [self] in
                    let cached = preRunCache
                    preRunCache = nil
                    OreTeamBridge.shared.notePreferred(.ear)
                    if !stop.isAsked, isSingleWhole, let cached,
                       cached.voice == voice, cached.fingerprint.matches(samples),
                       let open = ear.opened(), isTaught(open) {
                        continuation.resume(returning: [cached.words])
                        return
                    }
                    continuation.resume(returning: words(in: samples, pieces, voice, until: stop))
                }
            }
        } onCancel: {
            stop.now()
            self.cancelActivePreRun()
            self.ear.cancelActivePreRun()
        }
    }

    // MARK: - On the queue

    /// Under this many samples there is no word: 0.3 seconds.
    private static let shortest = 4_800
    private static let step = Int(ORE_SPEAKER_STEP_SAMPLES)
    private static let numbers = Int(ORE_SPEAKER_FDDT_DIM)

    private func words(
        in samples: [Float], _ pieces: [Range<Int>], _ voice: LeadingEarSource.Voice, until stop: OreSecondEar.Stop
    ) -> [[ASRResult.Word]]? {
        guard !stop.isAsked, voice.mark.count == Int(ORE_SPEAKER_DIM), voice.lock.count >= Self.numbers,
              pieces.allSatisfy({ $0.lowerBound >= 0 && $0.upperBound <= samples.count }),
              let open = ear.opened(), isTaught(open) else { return nil }
        ore_ear_set_abort(open.ear, { stop in
            guard let stop else { return 0 }
            return Unmanaged<OreSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            // The next reading of `OreSecondEar` hears everybody again.
            _ = ore_ear_set_speaker_cond(open.ear, nil, nil, 0)
            ore_ear_set_abort(open.ear, nil, nil)
            withExtendedLifetime(stop) {}
        }
        var heard: [[ASRResult.Word]] = []
        for piece in pieces {
            // From a row of the Lock's numbers on, so that both begin together.
            let row = min((piece.lowerBound + Self.step / 2) / Self.step, voice.lock.count / Self.numbers - 1)
            let start = row * Self.step
            guard piece.upperBound - start >= Self.shortest else {
                heard.append([])
                continue
            }
            let status = samples.withUnsafeBufferPointer { sound in
                voice.lock.withUnsafeBufferPointer { lock in
                    let set = ore_ear_set_speaker_cond(
                        open.ear, voice.mark, lock.baseAddress! + row * Self.numbers,
                        Int32(voice.lock.count / Self.numbers - row)
                    )
                    return set == ORE_OK
                        ? ore_ear_run(open.ear, sound.baseAddress! + start, Int32(piece.upperBound - start)) : set
                }
            }
            guard status == ORE_OK else { return nil }
            let shift = Double(start) / 16_000
            heard.append((0..<ore_ear_word_count(open.ear)).compactMap { index in
                var word = ore_ear_word()
                guard ore_ear_word_at(open.ear, index, &word) == 1, let text = word.text else { return nil }
                return ASRResult.Word(
                    text: String(cString: text), start: Double(word.begin) + shift, end: Double(word.end) + shift,
                    confidence: Double(word.certainty)
                )
            })
        }
        return heard
    }

    /// Whether the lesson that lies there now is attached to `open`.
    private func isTaught(_ open: OreSecondEar.Open) -> Bool {
        guard let stamp = SecondEarFileStamp(of: file), stamp != refused else { return false }
        if taught === open, checked == stamp { return true }
        guard ore_ear_model_load_lock(open.model, file.path, nil) == ORE_OK else {
            (taught, refused) = (nil, stamp)
            preLock.withLock { bridgeRefused = stamp }
            return false
        }
        (taught, checked) = (open, stamp)
        preLock.withLock { bridgeRefused = nil }
        return true
    }
}
