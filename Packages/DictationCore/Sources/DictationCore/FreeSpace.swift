import Foundation

/// How much room there is on the disk that holds a file or folder. The one
/// place that asks the system.
public enum FreeSpace {
    /// `nil` when the system gives no answer.
    public static func bytes(at url: URL) -> Int64? {
        let answer = ask(url)
        return larger(important: answer.important, now: answer.now)
    }

    /// `important` counts what the system could clear away for something that
    /// matters, so it is never truly less than what is free right `now`. Where
    /// it is, the system does not know: it says 0 on a disk with plenty of room.
    static func larger(important: Int64?, now: Int64?) -> Int64? {
        guard let important, let now else { return important ?? now }
        return max(important, now)
    }

    /// Through a URL of its own: a URL remembers its first answer, and a
    /// recording that keeps one would never see the disk fill up.
    static func ask(_ url: URL) -> (important: Int64?, now: Int64?) {
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        return (values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init))
    }
}
