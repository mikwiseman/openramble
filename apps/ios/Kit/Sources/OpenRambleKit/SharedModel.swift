import Foundation

/// Where the voice model is kept: in the App Group's container, so the
/// dictation keyboard opens the very file the app installed and the model is
/// on the iPhone once.
public enum SharedModel {
    public static let folderName = "Models"

    /// The models folder in the shared container, made if it is missing and
    /// kept out of iCloud Backup. `nil` when there is no shared container.
    public static func root(container: URL? = nil) -> URL? {
        guard let base = container ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedImports.appGroupIdentifier
        ) else { return nil }
        var folder = base.appending(path: folderName, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }
}
