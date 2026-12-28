import Foundation

/// Reading a file from disk.
///
/// Exists so that `Data(contentsOf:)` does not occur in the project. He accepts
/// any URL and http address will silently go online - which means automatic
/// checking the network surface would not be able to distinguish between reading settings and
/// undeclared data sending. Here the address must be a file one.
public enum LocalFile {
    public enum Failure: Error, Sendable, Equatable {
        case notAFileURL(String)
        case unreadable(String)
    }

    /// Read the entire local file.
    public static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else {
            throw Failure.notAFileURL(url.scheme ?? "no scheme")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
        defer { try? handle.close() }

        do {
            return try handle.readToEnd() ?? Data()
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
    }

    private static func temporaryPrefix(for url: URL) -> String {
        ".\(url.lastPathComponent).tmp."
    }

    /// Called in the same critical section as the destination's writers. A
    /// killed writer may have left several generations, even on first save.
    public static func removeAbandonedWrites(to url: URL) throws {
        var failure: Error?
        for file in try abandonedWrites(to: url) {
            do { try FileManager.default.removeItem(at: file) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private static func abandonedWrites(to url: URL) throws -> [URL] {
        guard url.isFileURL else { throw Failure.notAFileURL(url.scheme ?? "no scheme") }
        let folder = url.deletingLastPathComponent()
        let prefix = temporaryPrefix(for: url)
        let fm = FileManager.default
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: folder.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        return names.compactMap { name in
            guard name.hasPrefix(prefix) else { return nil }
            let suffix = name.dropFirst(prefix.count)
            guard suffix.utf8.count == 36, UUID(uuidString: String(suffix)) != nil else { return nil }
            let file = folder.appending(path: name, directoryHint: .notDirectory)
            let kind = try? fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
            return kind == .typeRegular ? file : nil
        }
    }

    /// The file, and whatever killed writers left beside it.
    static func withLeftovers(_ url: URL) -> [URL] {
        [url] + ((try? abandonedWrites(to: url)) ?? [])
    }

    /// Every file in a folder, however deep.
    static func everyFile(in folder: URL) -> [URL] {
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        return items.compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
        }
    }

    /// Writes a file that no backup takes along and that only this user account
    /// can read (`0600`) from the first byte. Only the file is marked: its
    /// folder can hold what the person does want in a backup, such as History.
    public static func writeOutOfBackup(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw CocoaError(.fileWriteUnknown)
        }
        let folder = url.deletingLastPathComponent()
        let temp = folder.appending(path: temporaryPrefix(for: url) + UUID().uuidString, directoryHint: .notDirectory)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: NSNumber(value: 0o600)]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        do {
            // Exclude the empty temp file before writing the first byte so no
            // byte of private data ever sits unexcluded on disk.
            hardenPrivateFile(at: temp)
            try data.write(to: temp, options: [])
            hardenPrivateFile(at: temp)
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
            hardenPrivateFile(at: url)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// Removes `url` if it exists. Missing files (`ENOENT`) succeed; any other
    /// filesystem error is thrown and never swallowed.
    public static func removeFileIfPresent(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        } catch let error as POSIXError where error.code == .ENOENT {
            return
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileNoSuchFileError || ns.code == NSFileReadNoSuchFileError) {
                return
            }
            if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) {
                return
            }
            throw error
        }
    }

    /// A file and whatever killed writers left beside it. Both are tried before
    /// either failure is thrown.
    public static func removeWithLeftovers(at url: URL) throws {
        let file = Result { try removeFileIfPresent(at: url) }
        try removeAbandonedWrites(to: url)
        try file.get()
    }

    /// Marks an existing private file as owner-read/write only (`0600`) and
    /// excluded from backups. Safe no-op when the file does not exist.
    /// Returns `true` when backup exclusion was verified on disk (or the file is absent).
    @discardableResult
    public static func hardenPrivateFile(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: url.path)
        return excludeFromBackup(at: URL(fileURLWithPath: url.path))
    }

    /// Marks an existing directory as excluded from backups without altering
    /// its POSIX permissions (for user-managed folders such as manual model
    /// directories). Never creates the directory when absent.
    @discardableResult
    public static func excludeDirectoryFromBackup(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return true
        }
        return excludeFromBackup(at: URL(fileURLWithPath: url.path, isDirectory: true))
    }

    /// Ensures a private directory exists (unless `createIfMissing == false`),
    /// is owner-only (`0700`), and is excluded from backups.
    /// Returns `true` when backup exclusion was verified on disk (or creation was skipped).
    @discardableResult
    public static func ensurePrivateDirectory(at url: URL, createIfMissing: Bool = true) throws -> Bool {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            guard createIfMissing else { return true }
            try fm.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: url.path)
        return excludeFromBackup(at: URL(fileURLWithPath: url.path, isDirectory: true))
    }

    /// Hardens an existing private directory (`0700`, excluded from backups) and
    /// every regular file inside it (`0600`, excluded from backups). Never
    /// creates the directory when absent. Returns `true` when every present
    /// directory and file verified its backup exclusion.
    @discardableResult
    public static func hardenPrivateDirectoryContents(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        var allExcluded = (try? ensurePrivateDirectory(at: url, createIfMissing: false)) == true
        guard let items = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else { return false }
        for item in items {
            if (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                if !hardenPrivateFile(at: item) { allExcluded = false }
            }
        }
        return allExcluded
    }

    /// Recursively hardens an existing private directory tree: every directory
    /// becomes `0700` and backup-excluded, and every regular file becomes `0600`
    /// and backup-excluded. Never creates the directory when absent.
    @discardableResult
    public static func hardenPrivateTree(at url: URL) -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return true
        }
        var allExcluded = (try? ensurePrivateDirectory(at: url, createIfMissing: false)) == true
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return false
        }
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            ) else {
                allExcluded = false
                continue
            }
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                if (try? ensurePrivateDirectory(at: item, createIfMissing: false)) != true {
                    allExcluded = false
                }
            } else if values.isRegularFile == true {
                if !hardenPrivateFile(at: item) {
                    allExcluded = false
                }
            }
        }
        return allExcluded
    }

    private static func excludeFromBackup(at url: URL) -> Bool {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        // Once in about eighty times on a busy Mac the mark was not there afterwards.
        for _ in 0..<3 {
            try? target.setResourceValues(values)
            target.removeAllCachedResourceValues()
            if (try? target.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true {
                return true
            }
        }
        return false
    }
}
