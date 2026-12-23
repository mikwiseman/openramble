import Foundation

/// The pieces of words Whisper writes with, by number.
///
/// Read from the model's own `vocab.json`, not from OpenAI's list: this teacher
/// uses 582 of the numbers for pieces of Indian, Georgian and Armenian words where
/// OpenAI's Whisper has caption noise ("laughs", "INAUDIBLE").
struct Vocabulary {
    /// How many there are. The numbers from here on are marks, not words.
    static let count = 50257

    private let pieces: [[UInt8]]

    init(file: URL) throws {
        let data = try? FileHandle(forReadingFrom: file).readToEnd()
        guard let data, let numbers = try? JSONDecoder().decode([String: Int].self, from: data) else {
            throw TeacherError.brokenModel("vocab.json")
        }
        try self.init(numbers)
    }

    init(_ numbers: [String: Int]) throws {
        let bytes = Self.bytes
        var pieces = [[UInt8]?](repeating: nil, count: Self.count)
        for (name, number) in numbers where pieces.indices.contains(number) {
            pieces[number] = name.unicodeScalars.compactMap { bytes[$0] }
        }
        self.pieces = pieces.compactMap { $0 }
        guard self.pieces.count == Self.count else { throw TeacherError.brokenModel("vocab.json") }
    }

    /// The words, without the marks between them. Letters can be split between two
    /// pieces, so the bytes are joined first; half a letter becomes "�".
    func text(_ tokens: some Sequence<Int>) -> String {
        String(decoding: tokens.filter { $0 < Self.count }.flatMap { pieces[$0] }, as: UTF8.self)
    }

    /// The file writes every byte as a letter one can print: the printable ones as
    /// themselves, the others from "Ā" on (GPT-2's way).
    private static var bytes: [Unicode.Scalar: UInt8] {
        var names: [Unicode.Scalar: UInt8] = [:], next: UInt32 = 256
        for byte in UInt8.min...UInt8.max {
            switch byte {
            case 0x21...0x7E, 0xA1...0xAC, 0xAE...0xFF: names[Unicode.Scalar(byte)] = byte
            default:
                names[Unicode.Scalar(next)!] = byte
                next += 1
            }
        }
        return names
    }

    static func trimmed(_ text: String) -> String {
        let letters = text.unicodeScalars
        guard let first = letters.firstIndex(where: { !$0.properties.isWhitespace }),
            let last = letters.lastIndex(where: { !$0.properties.isWhitespace })
        else { return "" }
        return String(letters[first...last])
    }
}
