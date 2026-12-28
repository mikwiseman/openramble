/// What one window's times say: which words stay, and where to listen on.
struct Passage {
    /// With their times, because the next window is told all of it.
    private(set) var kept: [Int] = []
    /// Rows of the picture to go on by.
    let step: Int

    /// - Parameter frames: rows of the window that hold sound.
    init(_ tokens: [Int], frames: Int, marks: Marks, vocabulary: Vocabulary) {
        func isTime(_ index: Int) -> Bool { tokens[index] >= marks.times }
        func hasWords(_ part: ArraySlice<Int>) -> Bool { !Vocabulary.trimmed(vocabulary.text(part)).isEmpty }

        // Two times next to each other: one sentence ends, another begins.
        var cuts = tokens.indices.dropFirst().filter { isTime($0) && isTime($0 - 1) }
        guard !cuts.isEmpty else {
            if hasWords(tokens[...]) { kept = tokens }
            step = frames
            return
        }
        let endsWithOneTime = !isTime(tokens.count - 2) && isTime(tokens.count - 1)
        if endsWithOneTime { cuts.append(tokens.count) }
        var from = 0
        for cut in cuts {
            // A sentence that takes no time was not said.
            if tokens[from] != tokens[cut - 1], hasWords(tokens[from..<cut]) { kept += tokens[from..<cut] }
            from = cut
        }
        // One time at the end: nobody speaks after it. Otherwise the last sentence was cut
        // off, so listen again from where it began. A mark is worth two rows. mlx-whisper would
        // listen to the same window for ever if that is its very beginning; we go on.
        let again = (tokens[from - 1] - marks.times) * 2
        step = endsWithOneTime || again == 0 ? frames : again
    }
}
