import DictationCore
import Foundation

#if os(macOS)
import ORE

/// The engine's Russian lip reader that also hears (`ore_lips_set_ear`), for one person's own trial.
///
/// It only opens the file that somebody laid there by hand. It never downloads anything, and writes
/// no picture, no sound and no word to disk or to a log. One take is read at a time, and a newer one
/// stops the work of the one before.
///
/// Half of the work needs only the pictures. `lookAhead` does it while the recognizer still listens, and
/// `read` goes on from there. Without it `read` does everything itself, with the same numbers.
public final class OreRussianLips: RussianLipsReading, @unchecked Sendable {
    /// How much of a next piece the open eyes decide. The rest is the same take read with closed eyes.
    private static let openEyes: Float = 0.6
    private static let beam: Int32 = 4

    private let file: URL
    private let queue = DispatchQueue(label: "is.waiwai.dictation.russian-lips", qos: .userInitiated)
    private let lock = NSLock()
    private var stop: Stop?
    /// Of the look ahead. The question about the same take doesn't stop it, the next take does.
    private var early: Stop?
    /// Only on `queue`.
    private var open: Open?
    private var pressure: DispatchSourceMemoryPressure?

    public init(file: URL) {
        self.file = file
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        // On the queue, so it is after the take that is being read.
        source.setEventHandler { [weak self] in self?.open = nil }
        source.activate()
        pressure = source
    }

    deinit { pressure?.cancel() }

    /// Has the file open for a take that is about to come. Returns at once.
    public func prepare() {
        queue.async { [self] in _ = opened() }
    }

    /// Gives the memory back. A take that is being read ends first, without an answer.
    public func rest() {
        lock.withLock { [stop, early] }.forEach { $0?.now() }
        queue.async { [self] in open = nil }
    }

    public func lookAhead(at film: LipCropSequence, until end: ContinuousClock.Instant) async {
        let early = Stop(at: end)
        lock.withLock {
            self.stop?.now()
            self.early?.now()
            self.early = early
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    if !early.isAsked { _ = opened()?.look(at: film, until: early) }
                    continuation.resume()
                }
            }
        } onCancel: {
            early.now()
        }
    }

    public func read(_ take: RussianLips.Take) async -> RussianLips.Answer? {
        let stop = Stop(at: take.end)
        lock.withLock {
            self.stop?.now()
            self.stop = stop
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(returning: stop.isAsked ? nil : opened()?.read(take, until: stop))
                }
            }
        } onCancel: {
            stop.now()
        }
    }

    private func opened() -> Open? {
        // Another file may lie there by now, or none.
        let mark = Self.mark(of: file)
        if open?.mark != mark { open = nil }
        if open == nil, let mark { open = Open(path: file.path, mark: mark) }
        return open
    }

    private struct Mark: Equatable {
        let size: Int
        let changed: Date?
        let number: UInt64?
    }

    private static func mark(of file: URL) -> Mark? {
        guard let facts = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path),
              facts[.type] as? FileAttributeType == .typeRegular, let size = (facts[.size] as? NSNumber)?.intValue else { return nil }
        return Mark(size: size, changed: facts[.modificationDate] as? Date, number: (facts[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        private let end: ContinuousClock.Instant

        init(at end: ContinuousClock.Instant) { self.end = end }

        var isAsked: Bool { lock.withLock { asked } || ContinuousClock.now >= end }
        func now() { lock.withLock { asked = true } }
    }

    /// The file with four sessions. Each of them reads the take once in its own way, so none does it twice.
    private final class Open {
        let mark: Mark
        private let model: OpaquePointer
        /// With open eyes and without the sound, then with it.
        private let seeing: OpaquePointer, both: OpaquePointer
        /// With closed eyes and without the sound, then with it.
        private let nothing: OpaquePointer, hearing: OpaquePointer
        private var sessions: [OpaquePointer] { [seeing, both, nothing, hearing] }
        private let pieces: [String]
        private let numbers: [String: Int]
        private let cutter: SentencePieceCutter
        /// What the eyes made of the film that `seeing` and `nothing` have read. Gone with its take.
        private var seen: (film: LipCropSequence, rows: [Float])?

        init?(path: String, mark: Mark) {
            guard let model = ore_lips_model_open(path, nil) else { return nil }
            let opened = (0..<4).compactMap { _ in ore_lips_open(model, 0) }
            guard ore_lips_model_ear_dim(model) > 0, let words = Self.words(of: model), opened.count == 4 else {
                opened.forEach { ore_lips_close($0) }
                ore_lips_model_close(model)
                return nil
            }
            (self.mark, self.model) = (mark, model)
            (seeing, both, nothing, hearing) = (opened[0], opened[1], opened[2], opened[3])
            (pieces, cutter) = words
            numbers = SentencePieceCutter.buildDictTable(pieces)
        }

        deinit {
            sessions.forEach { ore_lips_close($0) }
            ore_lips_model_close(model)
        }

        /// All that can be done before anybody knows what was heard.
        func look(at film: LipCropSequence, until stop: Stop) -> Bool {
            if seen?.film == film { return true }
            seen = nil
            let count = Int32(film.frameCount)
            guard film.isValid else { return false }
            return during(stop) {
                var rows: [Float]?, isShut = false
                Self.together(
                    { isShut = listen(nothing, to: nil) && ore_lips_encode_shut(nothing, count, nil) == ORE_OK },
                    { rows = eyes(on: film) }
                )
                guard isShut, var rows, let closed = closedEyes() else { return false }
                // Where no mouth was seen they are closed: that isn't zero, and a black picture isn't it either.
                for picture in 0..<film.frameCount where !film.faceSeen[picture] {
                    rows.replaceSubrange((picture * closed.count)..<((picture + 1) * closed.count), with: closed)
                }
                guard listen(seeing, to: nil), encode(seeing, rows, count) else { return false }
                seen = (film, rows)
                return true
            }
        }

        /// The way that was counted on people nobody had read: the sentence that open and closed eyes write
        /// together, and before it the question whether this face goes with this voice.
        func read(_ take: RussianLips.Take, until stop: Stop) -> RussianLips.Answer? {
            let count = Int32(take.film.frameCount), sound = take.hearing
            guard sound.dim == Int(ore_lips_model_ear_dim(model)), sound.frameCount > 0,
                  sound.frames.count == sound.frameCount * sound.dim else { return nil }
            let own = cutter.encodeDictIDs(take.words.joined(separator: " "), dict: numbers).map(Int32.init)
            // Words that can't be written in its pieces are not the same as none.
            guard own.isEmpty == take.words.isEmpty, own.count < Int(ORE_LIPS_MAX_NEXT), look(at: take.film, until: stop), let rows = seen?.rows else { return nil }
            defer { seen = nil }
            return during(stop) {
                // What is heard with closed eyes, and the same take with everything.
                var heard: [Int32] = [], isRead = false
                Self.together(
                    {
                        guard listen(hearing, to: sound), ore_lips_encode_shut(hearing, count, nil) == ORE_OK else { return }
                        heard = write(hearing, nil)?.words ?? []
                    },
                    { isRead = listen(both, to: sound) && encode(both, rows, count) }
                )
                // How likely the lips alone make what is heard, and how likely nothing at all does.
                guard isRead, !heard.isEmpty, let byLips = sureness(of: heard, seeing, nil),
                      let byNothing = sureness(of: heard, nothing, nil) else { return nil }
                let fit = (byLips - byNothing) / Double(heard.count + 1)
                guard fit > (own.isEmpty ? RussianLips.alone : RussianLips.fits) else { return RussianLips.Answer(fit: fit) }
                guard let said = write(both, hearing) else { return nil }
                // Nothing to be surer of.
                guard !own.isEmpty else { return RussianLips.Answer(fit: fit, words: words(said.words)) }
                guard let ramble = sureness(of: own, both, hearing) else { return nil }
                return RussianLips.Answer(fit: fit, words: words(said.words), gain: said.sureness - ramble)
            }
        }

        /// Two sessions at work at once. Neither touches what the other one writes.
        private static func together(_ first: () -> Void, _ second: () -> Void) {
            withoutActuallyEscaping(first) { first in
                withoutActuallyEscaping(second) { second in
                    nonisolated(unsafe) let works = [first, second]
                    DispatchQueue.concurrentPerform(iterations: 2) { works[$0]() }
                }
            }
        }

        private func during<Said>(_ stop: Stop, _ work: () -> Said) -> Said {
            for session in sessions {
                ore_lips_set_abort(session, { user in
                    guard let user else { return 0 }
                    return Unmanaged<Stop>.fromOpaque(user).takeUnretainedValue().isAsked ? 1 : 0
                }, Unmanaged.passUnretained(stop).toOpaque())
            }
            defer {
                for session in sessions { ore_lips_set_abort(session, nil, nil) }
                withExtendedLifetime(stop) {}
            }
            return work()
        }

        private func listen(_ session: OpaquePointer, to hearing: EncoderTapFrames?) -> Bool {
            guard let hearing else { return ore_lips_set_ear(session, nil, 0, 0) == ORE_OK }
            return hearing.frames.withUnsafeBufferPointer {
                ore_lips_set_ear(session, $0.baseAddress, Int32(hearing.frameCount), Int32(hearing.dim)) == ORE_OK
            }
        }

        private func eyes(on film: LipCropSequence) -> [Float]? {
            let count = film.frameCount
            var rows = [Float](repeating: 0, count: count * Int(ore_lips_model_dim(model)))
            let isRead = ore_lips_begin(seeing) == ORE_OK
                && film.lip.withUnsafeBufferPointer { lip in
                    film.face.withUnsafeBufferPointer { face in
                        ore_lips_feed(seeing, lip.baseAddress, face.baseAddress, Int32(count)) == ORE_OK
                    }
                }
                && rows.withUnsafeMutableBufferPointer { ore_lips_finish_rows(seeing, $0.baseAddress, Int32(count)) == ORE_OK }
            return isRead ? rows : nil
        }

        /// The row that `nothing` has for every picture.
        private func closedEyes() -> [Float]? {
            ore_lips_rows(nothing).map { Array(UnsafeBufferPointer(start: $0, count: Int(ore_lips_model_dim(model)))) }
        }

        private func encode(_ session: OpaquePointer, _ rows: [Float], _ count: Int32) -> Bool {
            rows.withUnsafeBufferPointer { ore_lips_encode_rows(session, $0.baseAddress, count, nil) == ORE_OK }
        }

        private func write(_ open: OpaquePointer, _ shut: OpaquePointer?) -> (words: [Int32], sureness: Double)? {
            var written = [Int32](repeating: 0, count: Int(ORE_LIPS_MAX_WRITTEN)), count: Int32 = 0, sureness: Float = 0
            guard ore_lips_two_write(open, shut, shut == nil ? 1 : OreRussianLips.openEyes, OreRussianLips.beam, &written, &count, &sureness) == ORE_OK,
                  sureness.isFinite else { return nil }
            return (Array(written.prefix(Int(count))), Double(sureness))
        }

        private func sureness(of sentence: [Int32], _ open: OpaquePointer, _ shut: OpaquePointer?) -> Double? {
            var sureness: Float = 0
            guard ore_lips_two_sure(open, shut, shut == nil ? 1 : OreRussianLips.openEyes, sentence, Int32(sentence.count), &sureness) == ORE_OK,
                  sureness.isFinite else { return nil }
            return Double(sureness)
        }

        private func words(_ written: [Int32]) -> [String] {
            written.filter { $0 > 3 && Int($0) < pieces.count }.map { pieces[Int($0)] }.joined()
                .split(separator: "\u{2581}").map(String.init)
        }

        // MARK: - The pieces of words in the file

        private static func words(of model: OpaquePointer) -> (pieces: [String], cutter: SentencePieceCutter)? {
            var facts = ore_lips_spm_info()
            guard ore_lips_model_has_dict(model) != 0, ore_lips_model_spm_info(model, &facts) == ORE_OK, facts.count > 0 else { return nil }
            var pieces: [String] = [], entries: [SentencePieceCutter.Entry] = []
            for index in 0..<ore_lips_model_vocab(model) {
                guard let piece = string({ ore_lips_model_dict_piece(model, index, $0, $1) }) else { return nil }
                pieces.append(piece)
            }
            for index in 0..<Int32(facts.count) {
                var score: Float = 0, kind: UInt32 = 1
                guard let piece = string({ ore_lips_model_spm_piece(model, index, $0, $1, &score, &kind) }) else { return nil }
                entries.append(.init(piece: piece, score: score, type: .init(rawValue: kind) ?? .normal))
            }
            let name = withUnsafePointer(to: facts.normalizer_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: facts.normalizer_name)) { String(cString: $0) }
            }
            return (pieces, SentencePieceCutter(entries: entries, spec: .init(
                modelType: .init(rawValue: Int(facts.model_type)) ?? .unigram, unkID: Int(facts.unk_id),
                byteFallback: facts.byte_fallback != 0, addDummyPrefix: facts.add_dummy_prefix != 0,
                removeExtraWhitespaces: facts.remove_extra_whitespaces != 0, escapeWhitespaces: facts.escape_whitespaces != 0,
                treatWhitespaceAsSuffix: facts.treat_whitespace_as_suffix != 0, normalizerName: name
            )))
        }

        /// The first call says how long it is, the second one writes it.
        private static func string(_ tell: (UnsafeMutablePointer<CChar>?, Int) -> Int32) -> String? {
            let length = Int(tell(nil, 0))
            guard length >= 0 else { return nil }
            var bytes = [CChar](repeating: 0, count: length + 1)
            guard bytes.withUnsafeMutableBufferPointer({ Int(tell($0.baseAddress, $0.count)) }) == length else { return nil }
            return String(decoding: bytes.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
    }
}
#endif
