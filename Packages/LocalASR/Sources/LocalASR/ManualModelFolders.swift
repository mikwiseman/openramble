import DictationCore
import Foundation

/// The folders for models that a person puts there by hand. They stay out of
/// backups like the downloaded ones, and their rights stay the person's.
public enum ManualModelFolders {
    public static let names = ["SecondEar", "VoiceCleaner", "Eyes", "LipReader"]

    /// Still try the remaining folders when one could not be excluded.
    @discardableResult
    public static func excludeExistingFromBackup(inModels models: URL) -> Bool {
        var allExcluded = true
        for name in names {
            let folder = models.appending(path: name, directoryHint: .isDirectory)
            if !LocalFile.excludeDirectoryFromBackup(at: folder) { allExcluded = false }
        }
        return allExcluded
    }
}
