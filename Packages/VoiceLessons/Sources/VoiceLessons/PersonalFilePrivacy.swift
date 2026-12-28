import Foundation

/// Owner-only permissions (`0600`/`0700`) and backup exclusion for
/// `Models/Personal/` files written by `VoiceLessons` and `LessonHelper`,
/// enforced from the first byte without adding package dependencies.
public enum PersonalFilePrivacy {
    /// Creates `url` if needed with mode `0700` and marks it excluded from backups.
    @discardableResult
    public static func ensurePrivateDirectory(at url: URL) throws -> Bool {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        }
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: url.path)
        return excludeFromBackup(at: URL(fileURLWithPath: url.path, isDirectory: true))
    }

    /// Marks an existing private file `0600` and excluded from backups.
    @discardableResult
    public static func hardenPrivateFile(at url: URL) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: url.path)
        return excludeFromBackup(at: URL(fileURLWithPath: url.path, isDirectory: false))
    }

    /// Writes `data` atomically to `url` with mode `0600` and backup exclusion
    /// set on the temporary file before the first byte is written.
    public static func writeOutOfBackup(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw CocoaError(.fileWriteUnknown)
        }
        let folder = url.deletingLastPathComponent()
        _ = try ensurePrivateDirectory(at: folder)
        let temp = folder.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)", isDirectory: false)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: NSNumber(value: 0o600)]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        do {
            _ = try hardenPrivateFile(at: temp)
            try data.write(to: temp, options: [])
            _ = try hardenPrivateFile(at: temp)
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
            _ = try hardenPrivateFile(at: url)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    private static func excludeFromBackup(at url: URL) -> Bool {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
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
