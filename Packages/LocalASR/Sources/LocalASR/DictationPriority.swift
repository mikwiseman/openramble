import Darwin
import DictationCore
import Foundation

/// One process-owned POSIX lock signals interactive dictation. CLI probes use
/// F_GETLK without acquiring the lock, so they can never delay key-down.
/// Keep one instance per process: closing any descriptor for a POSIX-locked
/// inode releases that process's locks. Never unlink the rendezvous file.
public final class DictationPriority: @unchecked Sendable {
    private let descriptor: Int32
    private let mutex = NSLock()
    private var held = false

    /// Where the app and the command-line tool meet, under the folder that
    /// holds OpenRamble's own (Application Support for the installed one).
    public static func location(under root: URL) -> URL {
        root.appending(path: "OpenRamble/dictation-priority.lock")
    }

    /// The place has no default: a test that forgot to name one would hold the
    /// lock of the Ramble somebody is dictating into.
    public init(url location: URL) throws {
        try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        descriptor = open(location.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw Self.failure() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw CocoaError(.fileReadNoPermission)
        }
        LocalFile.hardenPrivateFile(at: location)
    }

    deinit { close(descriptor) }

    public func setActive(_ active: Bool) throws {
        try mutex.withLock {
            guard active != held else { return }
            var claim = Self.claim(type: active ? F_WRLCK : F_UNLCK)
            guard fcntl(descriptor, F_SETLK, &claim) == 0 else { throw Self.failure() }
            held = active
        }
    }

    public func isActive() throws -> Bool {
        try mutex.withLock {
            if held { return true }
            var query = Self.claim(type: F_WRLCK)
            guard fcntl(descriptor, F_GETLK, &query) == 0 else { throw Self.failure() }
            return query.l_type != F_UNLCK
        }
    }

    public func waitForTurn() async throws {
        while try isActive() {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func claim(type: Int32) -> flock {
        flock(l_start: 0, l_len: 1, l_pid: 0, l_type: Int16(type), l_whence: Int16(SEEK_SET))
    }

    private static func failure() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
