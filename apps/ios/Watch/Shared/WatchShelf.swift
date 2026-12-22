import Foundation

/// The recordings the iPhone has not confirmed yet. The folder is the list:
/// what lies in it is still to be sent, also after a restart of the watch.
struct WatchShelf: Sendable {
    let folder: URL

    static func standard() throws -> WatchShelf {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return try WatchShelf(folder: support.appending(path: "Clips", directoryHint: .isDirectory))
    }

    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A recording waits here for minutes or a day. It has no place in a backup.
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        self.folder = folder
    }

    func url(of clip: WatchClip) -> URL { folder.appending(path: clip.fileName) }

    /// Oldest first, without the one that is being recorded now.
    func clips(except recording: UUID? = nil) -> [WatchClip] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap(WatchClip.init(fileName:))
            .filter { $0.id != recording }
            .sorted { $0.recordedAt < $1.recordedAt }
    }

    /// A file without a single sound in it, left when the watch stopped right
    /// at the start. There is nothing to send.
    func removeEmpty(except recording: UUID? = nil) {
        for clip in clips(except: recording) {
            let size = try? url(of: clip).resourceValues(forKeys: [.fileSizeKey]).fileSize
            if size == 0 { try? FileManager.default.removeItem(at: url(of: clip)) }
        }
    }

    /// The iPhone has it.
    func remove(_ id: UUID) {
        for clip in clips() where clip.id == id { try? FileManager.default.removeItem(at: url(of: clip)) }
    }
}
