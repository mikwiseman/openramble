import DictationCore
import Foundation

/// Testable, numbers-only batch runner shared by `asr-bench count-cleaner`.
///
/// Never throws or logs user file paths or recognized words: unreadable owner
/// or take files return `nil` / increment `skipped`, and only integer counts
/// (`VoiceCleaningCounts`) leave this layer.
public enum VoiceCleanerBatch {
    private static let audioExtensions: Set<String> = ["wav", "m4a", "caf", "mp3", "flac", "ogg"]

    /// Reads 16 kHz mono samples from an owner reference file without throwing
    /// an error that could carry its filename to stderr. Returns `nil` when
    /// unreadable or shorter than `OreVoiceCleaner.minimumOwnerSamples` (0.5 s).
    public static func loadOwnerSamples(
        from url: URL,
        reader: AudioFileReader = AudioFileReader()
    ) -> (full: [Float], prefix10s: [Float])? {
        guard let samples = try? reader.samples(from: url),
              samples.count >= OreVoiceCleaner.minimumOwnerSamples else {
            return nil
        }
        let prefix = Array(samples.prefix(OreVoiceCleaner.maximumOwnerSamples))
        return (samples, prefix)
    }

    /// A check manifest can refer only to samples inside its own folder.
    /// In particular it cannot borrow a lesson from History through a link.
    public static func checkFile(_ path: String, in folder: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !path.utf8.contains(0) else { return nil }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let file = root.appending(path: path, directoryHint: .notDirectory).resolvingSymlinksInPath()
        guard file.pathComponents.starts(with: root.pathComponents),
              !file.pathComponents.contains(where: { $0.lowercased() == "history" }),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    /// Collects audio files from file/directory inputs in deterministic order,
    /// skipping non-audio files and an optional `ownerFile` if present inside
    /// an input directory.
    public static func collectAudioFiles(from inputs: [URL], excluding ownerFile: URL?) -> [URL] {
        let excluded = ownerFile?.standardizedFileURL.path
        var result: [URL] = []
        let fm = FileManager.default
        for input in inputs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: input.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: input,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let url as URL in enumerator {
                        guard audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
                        if url.standardizedFileURL.path == excluded { continue }
                        result.append(url)
                    }
                }
            } else if audioExtensions.contains(input.pathExtension.lowercased()),
                      input.standardizedFileURL.path != excluded {
                result.append(input)
            }
        }
        result.sort { $0.path < $1.path }
        return result
    }

    /// Runs the exact Mac app voice-cleaning gate over `files` and returns only
    /// integer counts (`VoiceCleaningCounts`).
    public static func count(
        files: [URL],
        readSamples: @Sendable (URL) -> [Float]?,
        buildMarks: @Sendable ([Float]) async -> [Float]?,
        scanLikeness: @Sendable ([Float]) async -> Float?,
        clean: @Sendable ([Float]) async -> [Float]?,
        transcribe: @Sendable (_ levelledSamples: [Float], _ marks: [Float]) async -> String?
    ) async -> VoiceCleaningCounts {
        var counts = VoiceCleaningCounts()
        for file in files {
            guard let plainSamples = readSamples(file),
                  plainSamples.count >= OreVoiceCleaner.minimumTakeSamples,
                  let plainMarks = await buildMarks(plainSamples) else {
                counts.skipped += 1
                continue
            }
            let summary = VoiceCleaning.summarize(marks: plainMarks)
            guard let plainText = await transcribe(LocalTranscriber.levelled(plainSamples), plainMarks) else {
                counts.skipped += 1
                continue
            }

            let hasPlain = !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasPlain, summary.shouldClean else {
                counts.record(
                    summary: summary,
                    plainText: plainText,
                    cleanedText: nil,
                    plainLikeness: nil,
                    cleanedLikeness: nil
                )
                continue
            }

            var cleanedText: String?
            var plainLikeness: Float?
            var cleanedLikeness: Float?

            if let cleaned = await clean(plainSamples),
               cleaned.count >= OreVoiceCleaner.minimumTakeSamples {
                let levelled = LocalTranscriber.levelled(cleaned)
                let pLike = await scanLikeness(plainSamples)
                let cMarks = await buildMarks(levelled)
                let cLike = await scanLikeness(levelled)
                if let pLike, let cMarks, let cLike,
                   let cText = await transcribe(levelled, cMarks) {
                    plainLikeness = pLike
                    cleanedLikeness = cLike
                    cleanedText = cText
                }
            }

            counts.record(
                summary: summary,
                plainText: plainText,
                cleanedText: cleanedText,
                plainLikeness: plainLikeness,
                cleanedLikeness: cleanedLikeness
            )
        }
        return counts
    }
}
