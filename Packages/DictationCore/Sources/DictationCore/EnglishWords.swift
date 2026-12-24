import Foundation

/// A Bloom filter over the lower case words of SCOWL up to size 50. It can
/// call a rare name ordinary (about one in a hundred), which leaves the name as
/// it was heard; it never calls an ordinary word a name. Built by
/// `scripts/build_en_words.py` in the form of `ru-words.bloom`, as are the first
/// names that `OrdinaryWords` reads with it.
struct EnglishWords: Sendable {
    private let bits: [UInt8]
    private let size: UInt64
    private let probes: UInt64

    static let common = EnglishWords.load()

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 9, bytes.prefix(4).elementsEqual("RUW1".utf8) else { return nil }
        probes = UInt64(bytes[4])
        size = (0..<4).reduce(0) { $0 | UInt64(bytes[5 + $1]) << (8 * UInt64($1)) }
        bits = Array(bytes.dropFirst(9))
        guard size > 0, UInt64(bits.count) * 8 >= size else { return nil }
    }

    /// Without the list every word is ordinary, so no word becomes a name.
    private init() { bits = [0xFF]; size = 8; probes = 1 }

    static func load(_ list: String = "en-words") -> EnglishWords {
        guard let url = Bundle.module.url(forResource: list, withExtension: "bloom"),
              let data = try? LocalFile.read(url), let words = EnglishWords(data) else { return EnglishWords() }
        return words
    }

    func contains(_ word: String) -> Bool {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in word.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        let first = hash & 0xFFFF_FFFF
        let step = hash >> 32 | 1
        return (0..<probes).allSatisfy { probe in
            let place = (first + probe * step) % size
            return bits[Int(place >> 3)] & (1 << UInt8(place & 7)) != 0
        }
    }
}
