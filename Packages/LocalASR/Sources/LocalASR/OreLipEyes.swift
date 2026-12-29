import DictationCore
import Foundation

/// What the eyes of the lip reader gave for one film.
public struct LipRows: Sendable, Equatable {
    /// Which reader's eyes they are (`ore_lips_model_mark`).
    public let reader: UInt64
    public let width: Int
    /// Picture after picture.
    public let numbers: [Float]

    public init(reader: UInt64, width: Int, numbers: [Float]) {
        (self.reader, self.width, self.numbers) = (reader, width, numbers)
    }
}

#if os(macOS)
import ORE

/// The eyes of the lip reader alone, for a lesson: what they make of a film is all that
/// `ramble-lessons --lips` needs of it, and no picture can be made of it again.
///
/// It opens the reader's file a second time, so a dictation that is read meanwhile isn't disturbed
/// and the numbers are the same with and without a part that was learned before.
public final class OreLipEyes: @unchecked Sendable {
    private let path: LipReadingPolicy.LocalModelPath
    private let queue = DispatchQueue(label: "is.waiwai.dictation.lip-eyes", qos: .userInitiated)
    private var open: Open?

    /// The whole reader, as everybody has it: what a person's lessons brought must not vouch for the next one.
    private let witness: OreLipsReader

    public convenience init(modelPath: LipReadingPolicy.LocalModelPath) {
        self.init(modelPath: modelPath, witness: OreLipsReader(modelPath: modelPath))
    }

    init(modelPath: LipReadingPolicy.LocalModelPath, witness: OreLipsReader) { (path, self.witness) = (modelPath, witness) }

    /// Nil where the file can't be opened, or the film is none.
    public func look(at film: LipCropSequence) async -> LipRows? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if open == nil { open = Open(path.path) }
                continuation.resume(returning: film.isValid ? open?.look(at: film) : nil)
            }
        }
    }

    /// The lesson is over, and the memory goes back.
    public func rest() {
        queue.async { [self] in open = nil }
        witness.rest()
    }

    // MARK: - Whose lips they are

    /// What the eyes gave for a film, and how likely the reader finds words with it and with nothing to
    /// see: the mean of the natural logarithm for each piece of a word, and for the end.
    public struct Testimony: Sendable, Equatable {
        public let rows: LipRows
        public let seen, blind: Double
    }

    /// Whether these lips said `text` nobody can tell from the voice. A film of somebody else makes the
    /// words hardly likelier than a black picture does.
    public func look(at film: LipCropSequence, hearing text: String) async -> Testimony? {
        let words = text.split(whereSeparator: \.isWhitespace).flatMap { LipJoin.spoken(String($0)) }
        guard film.isValid, film.frameCount > 0, !words.isEmpty else { return nil }
        func chance() -> Double? {
            var before = witness.initialPrefix, sum = 0.0
            witness.expect([words])
            for word in words {
                let said = witness.word(after: before, word: word)
                guard said.score.isFinite else { return nil }
                (sum, before) = (sum + said.score, said.next)
            }
            let end = witness.end(after: before)
            return end.isFinite ? (sum + end) / Double(before.count + 1) : nil
        }
        func show(_ lip: [UInt8], _ face: [UInt8]) async -> Bool {
            let take = DictationSessionID()
            guard await witness.begin(take), await witness.feed(lip: lip, face: face, frameCount: film.frameCount, for: take),
                  await witness.finishFilm(take, within: nil) else { return false }
            return witness.turn(to: 0..<film.frameCount, of: take)
        }
        let nothing = [UInt8](repeating: 0, count: film.lip.count)
        guard await show(film.lip, film.face), let rows = witness.filmRows, let seen = chance(),
              await show(nothing, nothing), let blind = chance() else { return nil }
        return Testimony(rows: rows, seen: seen, blind: blind)
    }

    private final class Open {
        private let model, session: OpaquePointer

        init?(_ path: String) {
            guard let model = ore_lips_model_open(path, nil) else { return nil }
            guard let session = ore_lips_open(model, 0) else {
                ore_lips_model_close(model)
                return nil
            }
            (self.model, self.session) = (model, session)
        }

        deinit {
            ore_lips_close(session)
            ore_lips_model_close(model)
        }

        func look(at film: LipCropSequence) -> LipRows? {
            let width = Int(ore_lips_model_dim(model))
            guard ore_lips_encode(session, film.lip, film.face, Int32(film.frameCount), nil) == ORE_OK,
                  let rows = ore_lips_rows(session) else { return nil }
            defer { ore_lips_trim(session) }
            return LipRows(
                reader: ore_lips_model_mark(model), width: width,
                numbers: Array(UnsafeBufferPointer(start: rows, count: film.frameCount * width))
            )
        }
    }
}
#endif
