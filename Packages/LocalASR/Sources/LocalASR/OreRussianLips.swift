import DictationCore
import Foundation

#if os(macOS)
import ORE

/// The engine's Russian lip reader that also hears (`ore_lips_set_ear`), for one person's own trial.
///
/// It only opens the file that somebody laid there by hand. It never downloads anything, and writes
/// no picture, no sound and no word to disk or to a log. One take is read at a time, and a newer one
/// stops the work of the one before.
public final class OreRussianLips: RussianLipsReading, @unchecked Sendable {
    /// How much of a next piece the open eyes decide. The rest is the same take read with closed eyes.
    private static let openEyes: Float = 0.6
    private static let beam: Int32 = 4

    private let file: URL
    private let queue = DispatchQueue(label: "is.waiwai.dictation.russian-lips", qos: .userInitiated)
    private let lock = NSLock()
    private var stop: Stop?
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
        lock.withLock { stop }?.now()
        queue.async { [self] in open = nil }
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

    /// The file with two sessions: one has its eyes open, the other one closed.
    private final class Open {
        let mark: Mark
        private let model: OpaquePointer
        private let seeing: OpaquePointer
        private let blind: OpaquePointer
        private let pieces: [String]
        private let numbers: [String: Int]
        private let cutter: SentencePieceCutter

        init?(path: String, mark: Mark) {
            guard let model = ore_lips_model_open(path, nil) else { return nil }
            guard ore_lips_model_ear_dim(model) > 0, let words = Self.words(of: model),
                  let seeing = ore_lips_open(model, 0) else {
                ore_lips_model_close(model)
                return nil
            }
            guard let blind = ore_lips_open(model, 0) else {
                ore_lips_close(seeing)
                ore_lips_model_close(model)
                return nil
            }
            (self.mark, self.model, self.seeing, self.blind) = (mark, model, seeing, blind)
            (pieces, cutter) = words
            numbers = SentencePieceCutter.buildDictTable(pieces)
        }

        deinit {
            ore_lips_close(seeing)
            ore_lips_close(blind)
            ore_lips_model_close(model)
        }

        /// The way that was counted on people nobody had read: the sentence that open and closed eyes write
        /// together, and before it the question whether this face goes with this voice.
        func read(_ take: RussianLips.Take, until stop: Stop) -> RussianLips.Answer? {
            let count = Int32(take.film.frameCount), hearing = take.hearing
            guard take.film.isValid, hearing.dim == Int(ore_lips_model_ear_dim(model)), hearing.frameCount > 0,
                  hearing.frames.count == hearing.frameCount * hearing.dim else { return nil }
            let own = cutter.encodeDictIDs(take.words.joined(separator: " "), dict: numbers).map(Int32.init)
            guard !own.isEmpty, own.count < Int(ORE_LIPS_MAX_NEXT) else { return nil }
            for session in [seeing, blind] {
                ore_lips_set_abort(session, { user in
                    guard let user else { return 0 }
                    return Unmanaged<Stop>.fromOpaque(user).takeUnretainedValue().isAsked ? 1 : 0
                }, Unmanaged.passUnretained(stop).toOpaque())
            }
            defer {
                for session in [seeing, blind] {
                    ore_lips_set_abort(session, nil, nil)
                    ore_lips_set_ear(session, nil, 0, 0)
                }
                withExtendedLifetime(stop) {}
            }

            // What is heard, with closed eyes.
            guard listen(blind, to: hearing), ore_lips_encode_shut(blind, count, nil) == ORE_OK,
                  let heard = write(blind, nil)?.words, !heard.isEmpty else { return nil }
            // How likely the lips alone make that, and how likely nothing at all does.
            guard let rows = look(at: take.film), encode(seeing, rows, count), let seen = sureness(of: heard, seeing, nil),
                  listen(blind, to: nil), ore_lips_encode_shut(blind, count, nil) == ORE_OK,
                  let nothing = sureness(of: heard, blind, nil) else { return nil }
            let fit = (seen - nothing) / Double(heard.count + 1)
            guard fit > RussianLips.fits else { return RussianLips.Answer(fit: fit) }

            // The same take once more with everything.
            guard listen(seeing, to: hearing), encode(seeing, rows, count),
                  listen(blind, to: hearing), ore_lips_encode_shut(blind, count, nil) == ORE_OK,
                  let both = write(seeing, blind), let ramble = sureness(of: own, seeing, blind) else { return nil }
            return RussianLips.Answer(fit: fit, words: words(both.words), gain: both.sureness - ramble)
        }

        private func listen(_ session: OpaquePointer, to hearing: EncoderTapFrames?) -> Bool {
            guard let hearing else { return ore_lips_set_ear(session, nil, 0, 0) == ORE_OK }
            return hearing.frames.withUnsafeBufferPointer {
                ore_lips_set_ear(session, $0.baseAddress, Int32(hearing.frameCount), Int32(hearing.dim)) == ORE_OK
            }
        }

        /// What the eyes make of the pictures. Where no mouth was seen they are closed, as `blind` has them
        /// for this take: that isn't zero, and a black picture isn't it either.
        private func look(at film: LipCropSequence) -> [Float]? {
            let count = film.frameCount, width = Int(ore_lips_model_dim(model))
            guard let closed = ore_lips_rows(blind).map({ Array(UnsafeBufferPointer(start: $0, count: width)) }) else { return nil }
            var rows = [Float](repeating: 0, count: count * width)
            let isRead = ore_lips_begin(seeing) == ORE_OK
                && film.lip.withUnsafeBufferPointer { lip in
                    film.face.withUnsafeBufferPointer { face in
                        ore_lips_feed(seeing, lip.baseAddress, face.baseAddress, Int32(count)) == ORE_OK
                    }
                }
                && rows.withUnsafeMutableBufferPointer { ore_lips_finish_rows(seeing, $0.baseAddress, Int32(count)) == ORE_OK }
            guard isRead else { return nil }
            for picture in 0..<count where !film.faceSeen[picture] {
                rows.replaceSubrange((picture * width)..<((picture + 1) * width), with: closed)
            }
            return rows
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
