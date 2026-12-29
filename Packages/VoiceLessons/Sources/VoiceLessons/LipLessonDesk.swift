import Foundation

/// What a lesson of the lips holds on the disk while its lines are read: for each line the numbers
/// that the reader's eyes made of it. No picture, no sound, and the words are lines of Ramble's own.
///
/// It lies beside what was learned and goes with the lesson, however that ends. Whatever a crash
/// left behind goes with the next look.
public final class LipLessonDesk {
    public static let name = "reading"

    /// `Models/PersonalLips`
    private let personal: URL
    private let folder: URL
    public private(set) var takes: [LipLessonTake] = []

    public init(in personal: URL) throws {
        self.personal = personal
        folder = personal.appendingPathComponent(Self.name, isDirectory: true)
        Self.sweep(personal)
        do {
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: personal)
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: folder)
        } catch { throw LessonError.broken("lip-desk") }
    }

    /// Another lip reader in the middle of a lesson would leave its first half without a meaning.
    public func lay(_ eyes: EyeNumbers, said line: String, onlyTests: Bool, at date: Date) throws {
        let id = "\(takes.count + 1)", file = folder.appendingPathComponent(id + ".eyes", isDirectory: false)
        do { try PersonalFilePrivacy.writeOutOfBackup(eyes.data, to: file) } catch { throw LessonError.broken("lip-desk") }
        takes.append(LipLessonTake(id: id, date: date, eyes: file.path, said: line, onlyTests: onlyTests))
    }

    /// - Parameters:
    ///   - reader: the file of the lip reader.
    ///   - current: the part that is worn now. The new one has to be at least as good.
    public func job(reader: String, current: String?) -> LipLessonJob {
        LipLessonJob(takes: takes, reader: reader, current: current, personal: personal.path)
    }

    /// The lesson is over, or nobody goes on with it.
    public func clear() {
        takes = []
        Self.sweep(personal)
    }

    /// What was learned stays, only the lines go, and what the helper hadn't finished.
    public static func sweep(_ personal: URL) {
        for name in [name, "unfinished"] {
            try? FileManager.default.removeItem(at: personal.appendingPathComponent(name, isDirectory: true))
        }
    }
}
