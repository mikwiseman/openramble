import Foundation

/// Owned by the camera's serial queue. Commit the same stable rows as the
/// hints buffer at a rollover or frozen-frame rewind, never the replay halo.
struct EnglishFilm {
    private var pictures: [Float] = []
    private var seen: [UInt8] = []
    private var half: [Float] = []
    private var base = 0
    private var failed = false
    private var provisional = false
    private var source: (guardModel: Data?, pictureModel: Data?)?

    mutating func append(
        engine: any EyesEngineRunning, epochStart: Int, skip: Int, through: Int,
        capacity: Int, live: Bool = false
    ) {
        guard !failed, through > skip else { return }
        let binding = (engine.fileSHA256, engine.pictureSHA256)
        if let source, source != binding { failed = true; return }
        source = binding
        guard engine.dimension == 256, engine.halfInputDimension == 512,
              let picture = engine.readPictures(),
              let input = engine.readHalfInput(maxSteps: (picture.count + 1) / 2),
              picture.count == picture.seen.count, picture.pictures.count == picture.count * 256,
              input.count.isMultiple(of: 512) else { failed = true; return }
        // Spatial rows are ready before the time blocks. Only a live copy
        // may have fewer complete guard rows than pairs of pictures.
        provisional = live
        let last = live ? min(through, (picture.count + 1) / 2) : through
        guard last > skip else { return }
        let ready = live ? min(last, input.count / 512) : last
        guard ready >= skip, input.count >= ready * 512, picture.count >= last * 2 - 1 else { failed = true; return }
        let start = epochStart + skip
        let end = base + half.count / 512
        guard start >= end else { failed = true; return }
        if start - end >= capacity {
            pictures = []; seen = []; half = []
            base = start
        }
        let gap = start - base - half.count / 512
        let blanks = (start - base) * 2 - seen.count
        if blanks > 0 {
            pictures += repeatElement(0, count: blanks * 256)
            seen += repeatElement(0, count: blanks)
            half += repeatElement(0, count: gap * 512)
        }
        let slots = (2 * skip)..<min(picture.count, 2 * last)
        seen += picture.seen[slots]
        pictures += picture.pictures[slots.lowerBound * 256..<slots.upperBound * 256]
        half += input[skip * 512..<ready * 512]
        let drop = half.count / 512 - capacity
        if drop > 0 {
            base += drop
            half.removeFirst(drop * 512)
            pictures.removeFirst(drop * 512)
            seen.removeFirst(drop * 2)
        }
    }

    func snapshot(session: DictationSessionID, digest: Data?, shift: Int) -> EnglishMouth? {
        guard !failed, !seen.isEmpty, source?.guardModel == nil || source?.guardModel == digest else { return nil }
        // A camera which started after audio sample zero needs leading blanks.
        let pad = base == 0 ? min(max(-shift, 0), 128) : 0
        return EnglishMouth(
            session: session, eyesSHA256: digest,
            pictures: pad == 0 ? pictures : Array(repeating: 0, count: pad * 512) + pictures,
            seen: pad == 0 ? seen : Array(repeating: 0, count: pad * 2) + seen,
            halfInput: pad == 0 ? half : Array(repeating: 0, count: pad * 512) + half,
            firstStep: base - shift - pad, live: provisional, pictureSHA256: source?.pictureModel
        )
    }
}
