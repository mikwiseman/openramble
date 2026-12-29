import Foundation

/// What one finished dictation says about whispers and lips. It lives as long as
/// it takes to count it.
public struct TakeSigns: Sendable {
    public let session: DictationSessionID
    /// The words that were written.
    public let text: String
    /// The sentence that the lips had a say in, where that was before the
    /// person's own spellings and marks. `nil`: it is `text`.
    public let withLips: String?
    /// The same one as it would be without the camera. `nil` when the camera
    /// changed nothing, or nobody knows what it changed.
    public let withoutLips: String?
    /// Ramble read the lips along with the sound.
    public let sawLips: Bool
    /// Ramble took the dictation for a whisper while it wrote it.
    public let isWhispered: Bool
    /// The sound of it. A whisper that Ramble had no need to know about is only
    /// heard in here.
    public let samples: [Float]

    public init(
        session: DictationSessionID, text: String, withLips: String? = nil, withoutLips: String? = nil,
        sawLips: Bool = false, isWhispered: Bool = false, samples: [Float] = []
    ) {
        self.session = session
        self.text = text
        self.withLips = withLips
        self.withoutLips = withoutLips
        self.sawLips = sawLips
        self.isWhispered = isWhispered
        // The queue may outlive the take. Keep only the prefix the detector
        // actually inspects, and no audio at all for a known whisper.
        let limit = VoiceOfferSignal.maximumAnalysisSamples
        if isWhispered {
            self.samples = []
        } else {
            self.samples = samples.count > limit ? Array(samples.prefix(limit)) : samples
        }
    }

    /// The numbers in it. It reads the sound, so it belongs beside the main
    /// thread.
    public func counted(at date: Date) -> CountedSigns {
        CountedSigns(
            words: RambleTakeMetrics.countWords(in: text),
            isWhispered: isWhispered || VoiceOfferSignal.soundsWhispered(samples: samples),
            lipWords: sawLips ? withoutLips.map { WordsChanged.count(in: withLips ?? text, since: $0) } ?? 0 : nil,
            date: date
        )
    }
}

/// One dictation, as numbers.
public struct CountedSigns: Sendable, Equatable {
    public let words: Int
    public let isWhispered: Bool
    /// How many of them came out differently because Ramble saw the lips. `nil`
    /// without the camera.
    public let lipWords: Int?
    public let date: Date

    public init(words: Int, isWhispered: Bool, lipWords: Int?, date: Date) {
        self.words = words
        self.isWhispered = isWhispered
        self.lipWords = lipWords
        self.date = date
    }
}

/// How many words of a text are not in another one, in the same order. Capitals,
/// accents and punctuation make no other word.
///
/// It says what is different, and not which of the two is right: nobody can
/// count that without the person.
public enum WordsChanged {
    /// Longer texts are compared up to here, so that an hour of speech costs no
    /// more than a moment.
    private static let longest = 2_000

    public static func count(in text: String, since other: String) -> Int {
        var new = SpokenFacts.words(in: text).map(LocalRambleRecallIndex.fold)[...]
        var old = SpokenFacts.words(in: other).map(LocalRambleRecallIndex.fold)[...]
        while let one = new.first, one == old.first { new.removeFirst(); old.removeFirst() }
        while let one = new.last, one == old.last { new.removeLast(); old.removeLast() }
        let (after, before) = (Array(new.prefix(longest)), Array(old.prefix(longest)))
        guard !after.isEmpty, !before.isEmpty else { return after.count }

        // The longest run of words that both have in this order.
        var row = [Int](repeating: 0, count: before.count + 1)
        for word in after {
            var corner = 0
            for (index, one) in before.enumerated() {
                let above = row[index + 1]
                row[index + 1] = word == one ? corner + 1 : max(above, row[index])
                corner = above
            }
        }
        return after.count - row[before.count]
    }
}

/// Whispers and lips, counted from the day this version came. Numbers and the
/// day, never a word, a sound or a picture, and like the other numbers they stay
/// when a dictation is deleted.
public struct WhispersAndLips: Codable, Sendable, Equatable {
    public struct Day: Codable, Sendable, Equatable {
        /// `YYYY-MM-DD` where the person was.
        public var dayKey: String
        public var takes: Int
        public var words: Int
    }

    /// One dictation in which Ramble read the lips.
    public struct Look: Codable, Sendable, Equatable {
        /// Its row in the library, if it has one.
        public var id: UUID?
        public var dayKey: String
        public var words: Int
        /// How many of them the lips changed.
        public var changed: Int
    }

    /// The days with a whisper, the oldest first.
    public private(set) var whispers: [Day] = []
    /// The dictations in which the lips were read, the words that came out
    /// differently, and the dictations those are in.
    public private(set) var looks = 0
    public private(set) var changedWords = 0
    public private(set) var changedLooks = 0
    /// The last of them, the newest at the end, and the day of the very first.
    public private(set) var lastLooks: [Look] = []
    public private(set) var firstLook: String?

    public init() {}

    private enum CodingKeys: String, CodingKey { case whispers, looks, changedWords, changedLooks, lastLooks, firstLook }

    /// What a later version may leave out is nothing yet, not a broken file.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        whispers = try values.decodeIfPresent([Day].self, forKey: .whispers) ?? []
        looks = try values.decodeIfPresent(Int.self, forKey: .looks) ?? 0
        changedWords = try values.decodeIfPresent(Int.self, forKey: .changedWords) ?? 0
        changedLooks = try values.decodeIfPresent(Int.self, forKey: .changedLooks) ?? 0
        lastLooks = try values.decodeIfPresent([Look].self, forKey: .lastLooks) ?? []
        firstLook = try values.decodeIfPresent(String.self, forKey: .firstLook)

        // Decodable integers can still overflow on the next take or when days
        // are summed. Leave headroom for additions and never rewrite a bad file.
        var remaining = Int.max / 2
        guard (0...remaining).contains(looks), (0...remaining).contains(changedWords),
              (0...remaining).contains(changedLooks),
              lastLooks.count <= SpokenFacts.most,
              lastLooks.allSatisfy({ $0.words > 0 && $0.changed >= 0 && $0.changed <= $0.words }),
              whispers.allSatisfy({ day in
                  guard day.takes > 0, day.takes <= day.words, day.words <= remaining else { return false }
                  remaining -= day.words
                  return true
              }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid counts"))
        }
    }

    public var whisperedTakes: Int { whispers.reduce(0) { $0 + $1.takes } }
    public var whisperedWords: Int { whispers.reduce(0) { $0 + $1.words } }

    /// Counts one dictation, and says whether there was anything to count.
    @discardableResult
    public mutating func add(_ take: CountedSigns, id: UUID?, timeZone: TimeZone = .current) -> Bool {
        guard take.words > 0, take.isWhispered || take.lipWords != nil else { return false }
        let key = RambleDay(take.date, timeZone: timeZone).key
        if take.isWhispered {
            if let day = whispers.firstIndex(where: { $0.dayKey == key }) {
                whispers[day].takes += 1
                whispers[day].words += take.words
            } else {
                whispers.append(Day(dayKey: key, takes: 1, words: take.words))
                whispers.sort { $0.dayKey < $1.dayKey }
            }
        }
        if let changed = take.lipWords.map({ min(max(0, $0), take.words) }) {
            looks += 1
            firstLook = min(firstLook ?? key, key)
            changedWords += changed
            if changed > 0 { changedLooks += 1 }
            lastLooks = (lastLooks + [Look(id: id, dayKey: key, words: take.words, changed: changed)])
                .suffix(SpokenFacts.most)
        }
        return true
    }

    /// The whispered words of each of the last days, today at the end.
    public func whisperedDays(today now: Date = Date(), timeZone: TimeZone = .current) -> [Int] {
        let today = RambleDay(now, timeZone: timeZone).serial
        var days = [Int](repeating: 0, count: SpokenFacts.most)
        for one in whispers {
            guard let day = RambleDay(key: one.dayKey) else { continue }
            let place = days.count - 1 - (today - day.serial)
            if days.indices.contains(place) { days[place] += one.words }
        }
        return days
    }

    /// Noon of a day as it is written here.
    public static func date(of dayKey: String, timeZone: TimeZone = .current) -> Date? {
        RambleDay(key: dayKey)?.noon(timeZone: timeZone)
    }
}

/// Where they are kept, on this device only.
public struct WhispersAndLipsStore: Sendable {
    public static let fileName = "whispers-and-lips.json"
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    /// `nil` when there is a file that cannot be read: it is not written over.
    public func load() -> WhispersAndLips? {
        guard fileURL.isFileURL, let data = FileManager.default.contents(atPath: fileURL.path) else {
            return FileManager.default.fileExists(atPath: fileURL.path) ? nil : WhispersAndLips()
        }
        return try? JSONDecoder().decode(WhispersAndLips.self, from: data)
    }

    public func save(_ numbers: WhispersAndLips) throws {
        guard fileURL.isFileURL else { throw LocalFile.Failure.notAFileURL(fileURL.scheme ?? "no scheme") }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(numbers), to: fileURL)
    }
}
