import Darwin
import Foundation

/// Which button asked for something to be deleted.
public enum DeletionScope: String, Codable, Sendable, Hashable, CaseIterable {
    case forgetMyVoice
    case forgetLips
    case deleteAllHistory
    case deletePersonalModel
}

/// One file as it was when the button was pressed. A file that has been changed,
/// replaced or made since is another one, whatever its name.
public struct FileMark: Codable, Sendable, Hashable {
    public let path: String
    private let number: UInt64
    private let made: [Int]
    private let written: [Int]
    private let bytes: Int64

    public enum State: Sendable {
        case gone, same, changed
        /// The disk doesn't say.
        case unknown
    }

    /// Nil where there is no file. Folders have no mark: what is in one can change.
    public init?(_ url: URL) {
        guard case let .success(mark) = Self.look(at: url.path), let mark else { return nil }
        self = mark
    }

    private init?(path: String, facts: stat) {
        guard facts.st_mode & S_IFMT != S_IFDIR else { return nil }
        self.path = path
        number = facts.st_ino
        made = [facts.st_birthtimespec.tv_sec, facts.st_birthtimespec.tv_nsec]
        written = [facts.st_mtimespec.tv_sec, facts.st_mtimespec.tv_nsec]
        bytes = facts.st_size
    }

    private static func look(at path: String) -> Result<FileMark?, POSIXError> {
        var facts = stat()
        guard lstat(path, &facts) != 0 else { return .success(FileMark(path: path, facts: facts)) }
        return errno == ENOENT || errno == ENOTDIR ? .success(nil) : .failure(POSIXError(.init(rawValue: errno) ?? .EIO))
    }

    public var state: State {
        switch Self.look(at: path) {
        case .failure: return .unknown
        case .success(self): return .same
        case .success(.some): return .changed
        case .success(nil):
            // A folder of that name isn't the file either.
            return FileManager.default.fileExists(atPath: path) ? .changed : .gone
        }
    }

    /// Whether it is still there, as far as anybody can tell.
    var isLeft: Bool { state == .same || state == .unknown }

    /// Deletes the file if it is still this very one. Whether it is gone.
    func delete() -> Bool {
        switch state {
        case .gone: true
        case .same: unlink(path) == 0
        case .changed, .unknown: false
        }
    }
}

/// What one button has not deleted yet: exact files, never a folder.
public struct PendingDeletionJob: Codable, Sendable, Equatable {
    public var scope: DeletionScope
    public var files: [FileMark]

    public init(scope: DeletionScope, files: [FileMark]) {
        self.scope = scope
        self.files = files
    }
}

/// `pending-deletions.json`: there is no such file while nothing is left to delete.
public struct PendingDeletionStore {
    public static let fileName = "pending-deletions.json"

    private let backing: PrivateJSONStore<[PendingDeletionJob]>

    public var fileURL: URL { backing.fileURL }

    public init(fileURL: URL) {
        backing = PrivateJSONStore(fileURL: fileURL)
    }

    public func load() -> [PendingDeletionJob] {
        backing.load() ?? []
    }

    public func save(_ jobs: [PendingDeletionJob]) throws {
        if jobs.isEmpty {
            try backing.clear()
        } else {
            try backing.save(jobs)
        }
    }
}

/// Deletes, and remembers what could not be deleted.
public enum PendingDeletionRunner {
    /// The person has pressed the button: everything there is goes now. Which
    /// files that is gets written down before the first one goes, so that a crash
    /// halfway is made good at the next start.
    /// - Parameter also: what has to go besides these files, or a way of its own to delete them.
    /// - Returns: whether nothing is left.
    public static func execute(
        _ scope: DeletionScope, files: [URL], folders: [URL] = [], store: PendingDeletionStore,
        also: () throws -> Void = {}
    ) -> Bool {
        let jobs = store.load()
        let others = jobs.filter { $0.scope != scope }
        let earlier = jobs.filter { $0.scope == scope }.flatMap(\.files).filter(\.isLeft)
        var marks = files.flatMap(LocalFile.withLeftovers).compactMap(FileMark.init)
        marks += folders.flatMap(LocalFile.everyFile).compactMap(FileMark.init)
        marks += earlier.filter { !marks.contains($0) }
        // Without this note the deletion still goes ahead: it is there for a
        // crash, and a full disk is no reason to keep what has to go.
        if !marks.isEmpty { try? store.save(others + [PendingDeletionJob(scope: scope, files: marks)]) }

        var isDone = (try? also()) != nil
        for mark in marks { _ = mark.delete() }
        for folder in folders where (try? LocalFile.removeFileIfPresent(at: folder)) == nil { isDone = false }

        let left = marks.filter(\.isLeft)
        try? store.save(left.isEmpty ? others : others + [PendingDeletionJob(scope: scope, files: left)])
        return isDone && left.isEmpty
    }

    public struct Outcome: Sendable, Equatable {
        /// Something is still there and is tried again at the next start.
        public var stuck: Set<DeletionScope> = []
        /// A file is no longer the one the person meant, so nothing was deleted.
        public var unclear: Set<DeletionScope> = []

        public init() {}
    }

    /// Finishes what an earlier press left, for these buttons only.
    public static func finish(
        _ scopes: Set<DeletionScope> = Set(DeletionScope.allCases), store: PendingDeletionStore
    ) -> Outcome {
        let jobs = store.load()
        var left: [PendingDeletionJob] = []
        var outcome = Outcome()
        for job in jobs {
            guard scopes.contains(job.scope) else { left.append(job); continue }
            guard !job.files.contains(where: { $0.state == .changed }) else {
                outcome.unclear.insert(job.scope)
                continue
            }
            let rest = job.files.filter { !$0.delete() }
            guard !rest.isEmpty else { continue }
            outcome.stuck.insert(job.scope)
            left.append(PendingDeletionJob(scope: job.scope, files: rest))
        }
        if left != jobs { try? store.save(left) }
        return outcome
    }
}
