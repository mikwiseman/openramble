import Foundation

/// "Learn my lips": what the lip reader's eyes gave for the newest dictations that may teach it, until
/// a lesson comes. Numbers only (`EyeNumbers`): no picture, no sound and no word. What was said stays in
/// History under the same name, and with a dictation its numbers go.
///
/// It lies beside what was learned, for its owner alone and outside of backups.
public struct LipLessonShelf: Sendable {
    public static let name = "dictations"

    /// One dictation on it.
    struct Row: Equatable {
        let id: UUID
        let date: Date
        let minutes: Double
        let file: URL
    }

    private let personal: URL
    private var folder: URL { personal.appendingPathComponent(Self.name, isDirectory: true) }

    /// - Parameter personal: `Models/PersonalLips`
    public init(in personal: URL) { self.personal = personal }

    /// Minutes that lie here at most. Twice what a lesson takes, because only about half of a dictation can teach:
    /// not its pauses, and no sentence with a number or a word in other letters.
    static let most = 2 * LipLessonChooser.most

    /// Keeps the numbers of a dictation, and lets go of the oldest ones over `most`.
    public func lay(_ eyes: EyeNumbers, of dictation: UUID) throws {
        do {
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: personal)
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: folder)
            try PersonalFilePrivacy.writeOutOfBackup(eyes.data, to: file(of: dictation))
        } catch { throw LessonError.broken("lip-shelf") }
        var minutes = 0.0
        for row in rows() {
            if minutes >= Self.most { try? FileManager.default.removeItem(at: row.file) }
            minutes += row.minutes
        }
    }

    /// The person deleted these, or changed what was said.
    public func drop(_ dictations: some Sequence<UUID>) {
        for dictation in dictations { try? FileManager.default.removeItem(at: file(of: dictation)) }
    }

    /// Only these are still in History.
    public func keep(only dictations: Set<UUID>) { drop(rows().lazy.map(\.id).filter { !dictations.contains($0) }) }

    /// Minutes that lie here, and those that are newer than `date`.
    public func minutes(since date: Date? = nil) -> (all: Double, new: Double) {
        let rows = rows()
        return (rows.reduce(0) { $0 + $1.minutes }, rows.reduce(0) { $0 + ($1.date > date ?? .distantPast ? $1.minutes : 0) })
    }

    /// What a lesson can take, with the words that History has for each. What History doesn't have any more goes.
    public func takes(said: (UUID) -> String?) -> [LipLessonTake] {
        rows().compactMap { row in
            guard let words = said(row.id) else {
                try? FileManager.default.removeItem(at: row.file)
                return nil
            }
            return LipLessonTake(id: row.id.uuidString, date: row.date, eyes: row.file.path, said: words)
        }
    }

    /// Nothing is left of them. What was learned stays.
    public func clear() { try? FileManager.default.removeItem(at: folder) }

    /// The newest first.
    func rows() -> [Row] {
        let known: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: known)) ?? []
        return files.compactMap { file -> Row? in
            guard file.pathExtension == Self.kind, let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let values = try? file.resourceValues(forKeys: Set(known)),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            return Row(id: id, date: date, minutes: Double(size) / Self.bytesPerMinute, file: file)
        }.sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    private static let kind = "eyes"
    /// 2 bytes for each of 768 numbers (`EyeNumbers`). The few of its head don't matter here.
    static let bytesPerMinute = 60 * LipLessonChooser.rate * 2 * 768

    private func file(of dictation: UUID) -> URL {
        folder.appendingPathComponent(dictation.uuidString + "." + Self.kind, isDirectory: false)
    }
}

/// When the lips of everyday dictations teach. A lesson takes a minute or two and 1 GB of memory, so the
/// Mac doesn't have to sleep, but it has to be left alone and on power, as for the voice (`LessonNight`).
public struct LipLessonNight: Equatable, Sendable {
    /// Minutes for the first lesson, and new ones for every other. Twenty sentences or so: one in five only
    /// tests, and four of those make an exam.
    public static let firstMinutes = 3.0, moreMinutes = 3.0
    /// The part of 19 MB, twice, and the numbers.
    static let space: Int64 = 500_000_000

    /// The Mac. Of the dictations' sound and the teacher it says nothing here.
    public var mac: LessonNight
    public var minutes, newMinutes: Double
    /// `nil` before the first lesson.
    public var sinceLesson: TimeInterval?
    /// Minutes that the last lesson asked for and didn't have.
    public var needed: Double

    public init(mac: LessonNight, minutes: Double, newMinutes: Double, sinceLesson: TimeInterval?, needed: Double = 0) {
        (self.mac, self.minutes, self.newMinutes) = (mac, minutes, newMinutes)
        (self.sinceLesson, self.needed) = (sinceLesson, needed)
    }

    /// Whether a lesson only waits for the Mac to be left alone. Until then nobody has to look again
    /// before the next dictation.
    public var isNear: Bool {
        guard minutes >= max(Self.firstMinutes, needed), mac.freeBytes ?? .max >= Self.space,
              mac.isOnCharger, !mac.isLowPower else { return false }
        return sinceLesson.map { $0 >= LessonNight.apart && newMinutes >= Self.moreMinutes } ?? true
    }

    public var mayStart: Bool {
        isNear && !mac.isHot && !mac.isBusy && !mac.isWatched && min(mac.sinceDictation, mac.sinceTouch) >= LessonNight.quiet
    }
}

/// Whether a film shows whoever said the words.
///
/// Voice Lock knows whose voice it was, and not whose face: a colleague may be the one in the picture. So the
/// words that were heard are laid before the reader twice, with the film and with nothing to see. Of 107
/// practice whispers of 35 people and 9,333 pairs with a stranger's lips, 1 pair in 1,000 came over this line,
/// and of the right ones 85 to 94 of 100.
public enum LipWitness {
    public static let line = 0.62

    /// - Parameters:
    ///   - seen: how likely the reader finds the words with the film, a piece of a word at a time, as a natural logarithm.
    ///   - blind: the same without a picture.
    public static func shows(seen: Double, blind: Double) -> Bool { seen.isFinite && blind.isFinite && seen - blind >= line }
}
