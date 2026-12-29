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

    public init(modelPath: LipReadingPolicy.LocalModelPath) { path = modelPath }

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
