import VoiceLessons

/// The 8,192 pieces the model writes words with.
struct Spelling {
    /// Opens a word.
    private static let mark = "\u{2581}"
    private let pieces: [String]
    private let numbers: [String: Int]
    /// Stands for a letter the model has no piece for.
    private let unknown: Int?

    init(_ file: SpeechModelFile) throws {
        guard case let .list(list)? = file.settings["tokenizer.ggml.tokens"] else { throw LessonError.broken("model-setting") }
        pieces = try list.map {
            guard case let .text(piece) = $0 else { throw LessonError.broken("model-setting") }
            return piece
        }
        numbers = Dictionary(zip(pieces, pieces.indices), uniquingKeysWith: { first, _ in first })
        unknown = numbers["<unk>"]
    }

    /// The pieces of a text as the model writes them, or nil if it holds something
    /// the model cannot write. For ё it writes the unknown piece, and the engine
    /// makes the letter of it (unknown_letter in engine/src/ore.c). As encode_term in engine/src/ore_decoder.c: again and
    /// again the two neighbours become one that make the piece with the lowest number.
    func numbers(of text: String) -> [Int]? {
        let words = text.replacing("\u{2026}", with: "...").split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        // By scalars and not by characters: a letter and its accent can be two pieces.
        var now = (Self.mark + words.joined(separator: Self.mark)).unicodeScalars.map { String($0) }
        while true {
            var best: (number: Int, at: Int)?
            for at in now.indices.dropLast() {
                if let number = numbers[now[at] + now[at + 1]], number < best?.number ?? .max { best = (number, at) }
            }
            guard let best else { break }
            now[best.at] += now.remove(at: best.at + 1)
        }
        let out = now.compactMap { numbers[$0] ?? ($0 == "ё" || $0 == "Ё" ? unknown : nil) }
        return out.count == now.count ? out : nil
    }

    func text(_ numbers: [Int]) -> String {
        let written = numbers.map { pieces[$0] }.filter { !$0.hasPrefix("<|") }.joined()
        return written.split(separator: Self.mark).joined(separator: " ")
    }
}
