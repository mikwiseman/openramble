import Foundation
import UniformTypeIdentifiers

/// Files handed to OpenRamble by its Share Extension, waiting in the shared App
/// Group container until the app moves them into its take store.
///
/// The container is excluded from iCloud Backup and readable after first unlock,
/// matching the app's own privacy boundary. Large files are copied to a `.part`
/// name first and renamed into place once whole so the app never opens a half-copied
/// recording.
public enum SharedImports {
    public static let appGroupIdentifier = "group.is.waiwai.dictation"
    public static let importURLScheme = "openramble"
    public static let importURL = URL(string: "openramble://import")!
    public static let pendingFolderName = "PendingImports"

    /// The shared folder where the Share Extension places audio/video files.
    public static func pendingDirectory(container: URL? = nil) -> URL? {
        guard let root = container ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else { return nil }
        var folder = root.appending(path: pendingFolderName, directoryHint: .isDirectory)
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    /// Every completed shared file waiting to be imported, oldest first.
    public static func listPending(container: URL? = nil) -> [URL] {
        guard let folder = pendingDirectory(container: container),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: folder,
                  includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else { return [] }
        return entries
            .filter { url in
                url.pathExtension.lowercased() != "part"
                    && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
            .sorted { lhs, rhs in
                let a = (try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let b = (try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return a < b
            }
    }

    /// Copies a shared file into the App Group container without loading it into
    /// memory (Share Extensions have a strict ~120 MB memory limit). Uses a `.part`
    /// suffix until the copy is complete so the main app never opens a partial file.
    @discardableResult
    public static func stage(
        from source: URL,
        suggestedExtension: String? = nil,
        container: URL? = nil
    ) throws -> URL {
        guard let folder = pendingDirectory(container: container) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let id = UUID().uuidString
        let ext = inferExtension(for: source, preferred: suggestedExtension)
        let partial = folder.appending(path: "\(id).part")
        let final = folder.appending(path: "\(id).\(ext)")
        let manager = FileManager.default
        try? manager.removeItem(at: partial)
        do {
            try manager.copyItem(at: source, to: partial)
            try? manager.setAttributes([
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ], ofItemAtPath: partial.path)
            try manager.moveItem(at: partial, to: final)
            return final
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }

    /// Infers a useful container extension so `AVAudioFile`, `AVAssetReader`, and
    /// `AVAudioPlayer` recognize the file even when the source app omitted one.
    public static func inferExtension(for url: URL, preferred: String? = nil) -> String {
        let fromURL = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !fromURL.isEmpty, fromURL != "audio", fromURL != "tmp", fromURL != "part" {
            return fromURL
        }
        if let preferred {
            let clean = preferred.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty, clean != "audio", clean != "tmp", clean != "part" {
                return clean
            }
        }
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           let ext = type.preferredFilenameExtension?.lowercased(), !ext.isEmpty {
            return ext
        }
        if let sniffed = sniffExtension(at: url) {
            return sniffed
        }
        return "m4a"
    }

    private static func sniffExtension(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16), head.count >= 4 else { return nil }
        let bytes = [UInt8](head)
        if bytes.starts(with: [0x52, 0x49, 0x46, 0x46]) { return "wav" } // RIFF
        if bytes.starts(with: [0x4F, 0x67, 0x67, 0x53]) { return "ogg" } // OggS
        if bytes.starts(with: [0x66, 0x4C, 0x61, 0x43]) { return "flac" } // fLaC
        if bytes.starts(with: [0x63, 0x61, 0x66, 0x66]) { return "caf" } // caff
        if bytes.starts(with: [0x49, 0x44, 0x33]) || (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
            return "mp3"
        }
        if bytes.count >= 12, Array(bytes[4..<8]) == [0x66, 0x74, 0x79, 0x70] { // ftyp
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if brand == "qt  " { return "mov" }
            if brand.hasPrefix("M4A") || brand.hasPrefix("M4B") { return "m4a" }
            return "mp4"
        }
        return nil
    }
}
