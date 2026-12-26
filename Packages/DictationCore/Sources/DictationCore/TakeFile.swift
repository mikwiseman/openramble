import Foundation

/// How much sound one of Ramble's own recordings holds, judged by its size: in
/// a file cut short, the header still says there is none.
public enum TakeFile {
    /// `WAVWriter`'s header, then 16 kHz mono in 16 bits, the one format that
    /// automatic recovery accepts.
    private static let headerBytes = 44
    private static let bytesPerSecond = 32_000

    /// Seconds of sound in the file, and none when there is no file.
    public static func seconds(at url: URL) -> TimeInterval {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return TimeInterval(max(0, bytes - headerBytes) / 2 * 2) / TimeInterval(bytesPerSecond)
    }

    /// Whether automatic recovery would bring this file back rather than
    /// delete it as a touched key.
    public static func holdsSpeech(at url: URL) -> Bool {
        DictationDurationPolicy.isWorthTranscribing(duration: seconds(at: url))
    }
}
