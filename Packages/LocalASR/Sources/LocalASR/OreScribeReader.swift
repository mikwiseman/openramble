#if os(macOS)
import Foundation
import ORE

/// The English recognizer read by Ramble's own engine: the same file as
/// `CohereEarReader` reads, without another library in the app. See
/// `ore_scribe.h`. Not used yet: it is measured on Macs first.
final class OreScribeReader: CohereReader {
    private let model: OpaquePointer
    private let scribe: OpaquePointer

    init?(_ file: URL) {
        guard let model = ore_scribe_model_open(file.path, nil) else { return nil }
        guard let scribe = ore_scribe_open(model, 0) else {
            ore_scribe_model_close(model)
            return nil
        }
        self.model = model
        self.scribe = scribe
    }

    deinit {
        ore_scribe_close(scribe)
        ore_scribe_model_close(model)
    }

    func read(_ samples: [Float], until stop: CohereSecondEar.Stop) -> CohereReading {
        read(samples, expecting: nil, until: stop)
    }

    /// Up to 35 seconds; there is nothing to say about a longer one. With the
    /// first recognizer's words of the same sound in `expected` it writes the
    /// same text, only sooner.
    func read(_ samples: [Float], expecting expected: String?, until stop: CohereSecondEar.Stop) -> CohereReading {
        ore_scribe_expect(scribe, expected)
        ore_scribe_set_abort(scribe, { stop in
            guard let stop else { return 0 }
            return Unmanaged<CohereSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            ore_scribe_set_abort(scribe, nil, nil)
            withExtendedLifetime(stop) {}
        }
        return switch ore_scribe_run(scribe, samples, Int32(clamping: samples.count), "en") {
        case ORE_OK: .text(ore_scribe_text(scribe).map { String(cString: $0) } ?? "")
        case ORE_ERR_MEMORY: .broken
        default: .nothing
        }
    }

    /// The file is brought back from the disk where the system dropped it, and
    /// half a second without speech has the graphics processor look at all of it.
    func warmUp() -> CohereReading {
        ore_scribe_model_read_ahead(model)
        let result = ore_scribe_run(scribe, [Float](repeating: 0, count: 8000), 8000, "en")
        return result == ORE_ERR_MEMORY ? .broken : .nothing
    }
}
#endif
