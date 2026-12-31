import MLX

/// What it costs that the model would not write exactly these words: minus the logarithm of their
/// chance, over every way to place them in time (NeMo's TDT loss, with its sigma).
///
/// The scores of 8,198 pieces and durations a cell are never kept for the way back. First they are
/// computed for all cells, a few at a time; then the ways are added up, which also gives how often each
/// arc is used; then they are computed once more, only where a way passes, and the use times the
/// logarithms has the slope of the loss.
struct Price {
    /// NeMo takes this off every piece's logarithm.
    static let sigma: Float = 0.02
    /// Cells computed at a time.
    private static let few = 1024
    /// A cell that a smaller share of the ways passes gives no slope.
    private static let used = 1e-6
    /// A cell that a smaller share passes the first time is left out from then on.
    private static let near = 1e-20
    /// The logarithm in a cell that was left out.
    private static let skipped = -50.0

    /// Where the prices of a clip come from: the network that decides, the sound's side of it, and the words' side.
    typealias Sides = (judge: Judge, heard: MLXArray, past: MLXArray)

    let net: SpeechNet
    let pieces: [Int]
    let past: MLXArray?
    /// The cells that matter; all of them until the first time is over.
    private(set) var cells: [Int32]?

    init(_ net: SpeechNet, pieces: [Int]) throws {
        (self.net, self.pieces) = (net, pieces)
        past = try net.past(pieces)
    }

    /// For a lesson that also changes the network that decides, so that nothing of it is known before.
    init(taught net: SpeechNet, pieces: [Int]) { (self.net, self.pieces, past) = (net, pieces, nil) }

    /// - Returns: the price, and its slope for what the encoder gave, [frames, 1024].
    mutating func callAsFunction(_ encoded: MLXArray) -> (price: Double, slope: MLXArray) {
        let judge = net.judge, past = past!
        let (price, slopes) = callAsFunction([encoded]) { (judge, judge.heard($0[0]), past) }
        return (price, slopes[0])
    }

    /// - Parameter numbers: what the price has a slope for; the first is what the encoder gave.
    /// - Returns: the price, and its slope for each of them.
    mutating func callAsFunction(_ numbers: [MLXArray], _ sides: @escaping ([MLXArray]) -> Sides) -> (price: Double, slopes: [MLXArray]) {
        let frames = numbers[0].dim(0), rows = pieces.count + 1, durations = net.durations
        let use = table(sides(numbers), frames: frames).walked()
        let all = 0..<(frames * rows)
        if cells == nil { cells = all.filter { use.passed($0) > Self.near }.map(Int32.init) }

        let passed = all.filter { use.passed($0) > Self.used }
        let places = passed.map(Int32.init), arcs = use.arcs
        let blank = MLXArray(passed.map { Float(arcs.blank[$0]) })
        let piece = MLXArray(passed.map { Float(arcs.piece[$0]) })
        let far = MLXArray(
            passed.flatMap { cell in (0..<durations).map { Float(arcs.duration[cell * durations + $0]) } }, [passed.count, durations])
        let me = self
        let (_, slopes) = vjp({ numbers in
            let logs = me.logarithms(sides(numbers), places)
            return [-((logs.blank * blank).sum() + (logs.piece * piece).sum() + (logs.durations * far).sum())]
        }, primals: numbers, cotangents: [MLXArray(Float(1))])
        eval(slopes)
        return (-use.chance, slopes)
    }

    private func table(_ sides: Sides, frames: Int) -> Cells {
        let rows = pieces.count + 1, durations = net.durations
        var out = Cells(frames: frames, rows: rows, durations: durations, filledWith: Self.skipped)
        eval(sides.heard, sides.past)
        let cells = cells ?? (0..<Int32(frames * rows)).map { $0 }
        for start in stride(from: 0, to: cells.count, by: Self.few) {
            let now = Array(cells[start..<min(start + Self.few, cells.count)]), logs = logarithms(sides, now)
            eval(logs.blank, logs.piece, logs.durations)
            let (blank, piece) = (logs.blank.asArray(Float.self), logs.piece.asArray(Float.self))
            let far = logs.durations.asArray(Float.self)
            for (i, cell) in now.enumerated() {
                out.blank[Int(cell)] = Double(blank[i])
                out.piece[Int(cell)] = Double(piece[i])
                for d in 0..<durations { out.duration[Int(cell) * durations + d] = Double(far[i * durations + d]) }
            }
        }
        // Nothing comes after the last piece.
        for frame in 0..<frames { out.piece[frame * rows + rows - 1] = Cells.never }
        return out
    }

    private func logarithms(_ sides: Sides, _ cells: [Int32]) -> (blank: MLXArray, piece: MLXArray, durations: MLXArray) {
        let rows = Int32(pieces.count + 1), next = pieces.map(Int32.init) + [0]
        let scores = sides.judge.decide(sides.heard, sides.past, MLXArray(cells.map { $0 / rows }), MLXArray(cells.map { $0 % rows }))
        let logs = scores.pieces - logSumExp(scores.pieces, axis: -1, keepDims: true) - Self.sigma
        let after = MLXArray(cells.map { next[Int($0 % rows)] }).expandedDimensions(axis: 1)
        return (
            logs[0..., net.blank], takeAlong(logs, after, axis: 1)[0..., 0],
            scores.durations - logSumExp(scores.durations, axis: -1, keepDims: true))
    }
}
