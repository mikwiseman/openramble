#if os(macOS)
import Foundation
import ORE

/// Ramble's own engine; see ore_scribe.h. It reads the same file as
/// `CohereEarReader`, and the app needs no other library for it.
final class OreScribeReader: CohereReader {
    private let model: OpaquePointer
    private let scribe: OpaquePointer
    private let requireMetal: Bool

    /// Only the speed comparison must reject a successful CPU fallback.
    init?(_ file: URL, requireMetal: Bool = false) {
        guard let model = ore_scribe_model_open(file.path, nil) else { return nil }
        guard let scribe = ore_scribe_open(model, 0) else {
            ore_scribe_model_close(model)
            return nil
        }
        self.model = model
        self.scribe = scribe
        self.requireMetal = requireMetal
    }

    deinit {
        ore_scribe_close(scribe)
        ore_scribe_model_close(model)
    }

    /// Up to 35 seconds; there is nothing to say about a longer one.
    func read(_ samples: [Float], knowing first: String, until stop: CohereSecondEar.Stop) -> CohereReading {
        ore_scribe_expect(scribe, first)
        ore_scribe_set_abort(scribe, { stop in
            guard let stop else { return 0 }
            return Unmanaged<CohereSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            ore_scribe_set_abort(scribe, nil, nil)
            withExtendedLifetime(stop) {}
        }
        switch ore_scribe_run(scribe, samples, Int32(clamping: samples.count), "en") {
        case ORE_OK:
            var timings = ore_scribe_timings()
            ore_scribe_last_timings(scribe, &timings)
            if requireMetal && timings.graphics == 0 { return .nothing }
            let text = ore_scribe_text(scribe).map { String(cString: $0) } ?? ""
            // If it wrote without an end, the engine kept none of it.
            return timings.pieces > 0 && text.isEmpty ? .nothing : .text(text)
        case ORE_ERR_MEMORY: return .broken
        default: return .nothing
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
