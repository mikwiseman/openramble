import Foundation

/// What one person sent, as `voices.py --whispers receive` leaves it. It only reads.
struct WhisperTakes {
    enum Kind: String, Decodable {
        /// The two samples: read aloud, and whispered.
        case aloud, lesson
        /// The sentences that count, and the seconds in which the person says nothing.
        case whisper, silent

        var isSample: Bool { self == .aloud || self == .lesson }
    }

    struct Take {
        let id: String
        let kind: Kind
        /// Its place in the round. Ramble learns from take to take, so the order counts.
        let at: Int
        let room: String?
        let sound: URL
        /// The film, the first picture's time in seconds from the first sound, and how many pictures the recorder took.
        let film: (file: URL, began: Double, pictures: Int)?
    }

    let number: String
    let takes: [Take]

    // MARK: The whisper round

    private struct Recorded: Decodable {
        struct Film: Decodable { let began: Double, pictures: Int }

        let id: String
        let kind: Kind
        let at: Int
        let room: String?
        let film: Film?
        let round: String
        let app: String
        let rate: Int
        let channels: Int
        let bits: Int
        let `try`: Bool?
    }

    private struct Person: Decodable {
        let left: String?
        let `try`: Bool?
    }

    /// - Parameter mayTry: a try has blank papers and is never counted, so nobody reads one by mistake.
    init(of number: String, in shelf: URL, mayTry: Bool) throws {
        self.number = number
        let folder = shelf.appending(path: "recordings/\(number)", directoryHint: .isDirectory)
        let json = JSONDecoder()
        let person = try json.decode(Person.self, from: Data(contentsOf: shelf.appending(path: "people/\(number).json")))
        guard person.left == nil else { throw Trouble("Person \(number) took the consent back.") }
        let recorded = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .map { try json.decode(Recorded.self, from: Data(contentsOf: $0)) }
            .sorted { $0.at < $1.at }
        guard mayTry || person.try != true && recorded.allSatisfy({ $0.try != true }) else {
            throw Trouble("Person \(number) is from a try. Say --try to read it all the same.")
        }
        let kinds = Dictionary(grouping: recorded, by: \.kind).mapValues(\.count)
        guard kinds == [.aloud: 1, .lesson: 1, .whisper: 10, .silent: 1], Set(recorded.map(\.at)).count == recorded.count,
              recorded.prefix(2).map(\.kind) == [.aloud, .lesson] else {
            throw Trouble("Person \(number) isn't whole, or not in order.")
        }
        guard recorded.allSatisfy({ ($0.round, $0.app, $0.rate, $0.channels, $0.bits) == ("whisper", "mac", 48_000, 3, 24) }) else {
            throw Trouble("Person \(number) has a take that didn't come from three microphones.")
        }
        takes = recorded.map { one in
            Take(
                id: one.id, kind: one.kind, at: one.at, room: one.room, sound: folder.appending(path: "\(one.id).wav"),
                film: one.film.map { (folder.appending(path: "\(one.id).mp4"), $0.began, $0.pictures) }
            )
        }
    }

    // MARK: The sound

    /// The three microphones side by side, as the Mac gave them: whole numbers of 24 bits.
    func sound(of take: Take) throws -> [Float] {
        let bytes = try [UInt8](Data(contentsOf: take.sound))
        func number(_ at: Int, _ count: Int) -> Int { (0 ..< count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        var at = 12
        while at + 8 < bytes.count {
            let name = String(decoding: bytes[at ..< at + 4], as: UTF8.self), size = number(at + 4, 4), body = at + 8
            guard body + size <= bytes.count else { break }
            if name == "fmt " {
                guard (number(body, 2), number(body + 2, 2), number(body + 4, 4), number(body + 14, 2)) == (1, 3, 48_000, 24) else { break }
            } else if name == "data", size > 0 {
                return stride(from: body, to: body + size, by: 3).map { at in
                    // Its 24 bits lie at the top of 32, so the sign comes along.
                    let value = UInt32(bytes[at]) << 8 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 24
                    return Float(Int32(bitPattern: value)) / 2_147_483_648
                }
            }
            at = body + size + size % 2
        }
        throw Trouble("The sound of take \(take.id) isn't what the recorder writes.")
    }
}

/// Why nothing was read. It never holds a word that somebody said.
struct Trouble: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
