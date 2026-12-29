import Foundation

/// What the lip reader's eyes gave for one dictation, as it waits on this Mac for
/// a lesson: so many numbers for each picture, and at which pictures each word
/// was said. No picture is in it and none can be made of it, and no word either:
/// the text stays in History, under the same name, and goes when History goes.
///
/// It is one person's face at work all the same. So it is kept like a recording:
/// only for its owner, outside of backups, and deleted with one press.
public struct EyeNumbers: Equatable, Sendable {
    /// 2 bytes for each of 768 numbers, 25 pictures a second: 2.3 MB a minute.
    static let name = Array("OREYES01".utf8)
    static let head = 8 + 8 + 4 + 4 + 4

    /// Which reader's eyes they were (`ore_lips_model_mark`). To another reader the numbers say nothing.
    public let reader: UInt64
    public let width: Int
    /// The pictures in which each word of the text was said, in the order of the text.
    public let words: [Range<Int>]
    /// Half floats, picture after picture.
    public let halves: [UInt16]

    public var pictures: Int { halves.count / width }

    /// - Parameter numbers: `ore_lips_rows`, picture after picture.
    public init(reader: UInt64, width: Int, words: [Range<Int>], numbers: [Float]) throws {
        try self.init(reader: reader, width: width, words: words, halves: numbers.map(Half.half))
    }

    private init(reader: UInt64, width: Int, words: [Range<Int>], halves: [UInt16]) throws {
        guard width > 0, width <= 4096, !halves.isEmpty, halves.count % width == 0, words.count < 1 << 16,
              halves.allSatisfy({ $0 & 0x7C00 != 0x7C00 })        // neither endless nor no number
        else { throw LessonError.broken("eyes") }
        let pictures = halves.count / width
        var last = 0
        for word in words {
            guard word.lowerBound >= last, word.upperBound <= pictures else { throw LessonError.broken("eyes") }
            last = word.lowerBound
        }
        (self.reader, self.width, self.words, self.halves) = (reader, width, words, halves)
    }

    /// The numbers of some pictures.
    public func numbers(_ pictures: Range<Int>) -> [Float] {
        halves[(pictures.lowerBound * width)..<(pictures.upperBound * width)].map(Half.float)
    }

    public var data: Data {
        var out = Data(Self.name)
        func put<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.littleEndian) { out.append(contentsOf: $0) } }
        out.reserveCapacity(Self.head + 8 * words.count + 2 * halves.count)
        put(reader)
        put(UInt32(width))
        put(UInt32(pictures))
        put(UInt32(words.count))
        for word in words {
            put(UInt32(word.lowerBound))
            put(UInt32(word.upperBound))
        }
        halves.map(\.littleEndian).withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }

    public init(_ data: Data) throws {
        let parts = try data.withUnsafeBytes { bytes -> (UInt64, Int, [Range<Int>], [UInt16]) in
            func number(_ at: Int) -> Int { Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
            guard bytes.count >= Self.head, bytes.prefix(8).elementsEqual(Self.name) else { throw LessonError.broken("eyes") }
            let (width, pictures, count) = (number(16), number(20), number(24)), from = Self.head + 8 * count
            guard width <= 4096, count < 1 << 16, bytes.count == from + 2 * width * pictures else { throw LessonError.broken("eyes") }
            let words = try (0..<count).map { index -> Range<Int> in
                let (start, end) = (number(Self.head + 8 * index), number(Self.head + 8 * index + 4))
                guard start <= end else { throw LessonError.broken("eyes") }
                return start..<end
            }
            let halves = (0..<width * pictures).map {
                UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: from + 2 * $0, as: UInt16.self))
            }
            return (UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)), width, words, halves)
        }
        try self.init(reader: parts.0, width: parts.1, words: parts.2, halves: parts.3)
    }
}
