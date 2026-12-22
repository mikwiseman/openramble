import DictationCore
import Foundation

/// Zero-cloud `.ramblepack` export and import bridging iPhone `TakeStore`,
/// `WordBook`, and `VoiceLockProfile` via `ContinuityBundle` (AirDrop / Files).
@MainActor
enum ContinuityPackService {
    struct ImportReport: Equatable, Sendable {
        let takesAdded: Int
        let wordsAdded: Int
        let wordsUpdated: Int
        let voiceLockImported: Bool
        let sha256Hex: String

        var summary: String {
            var parts: [String] = []
            if takesAdded > 0 { parts.append(String(localized: "Dictations: \(takesAdded)")) }
            let wordTotal = wordsAdded + wordsUpdated
            if wordTotal > 0 { parts.append(String(localized: "Words: \(wordTotal)")) }
            if voiceLockImported { parts.append(String(localized: "Voice Lock")) }
            if parts.isEmpty { return String(localized: "Everything in this pack is already here.") }
            return ([String(localized: "Added")] + parts).dotted
        }
    }

    static func defaultExportURL(now: Date = .now) -> URL {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: now)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "OpenRambleContinuity", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "OpenRamble-\(stamp).\(ContinuityBundle.fileExtension)")
    }

    /// Exports takes (with flags, shaped text, and optional small audio), dictionary,
    /// snippets, and Voice Lock metadata into a SHA-256 verified `.ramblepack`.
    @discardableResult
    static func exportPack(
        to destinationURL: URL,
        store: TakeStore,
        words: WordBook,
        voiceLockProfile: VoiceLockProfile?,
        includeAudioUpToBytes: Int = 4 * 1024 * 1024
    ) throws -> String {
        let items: [ContinuityBundle.TakeItem] = store.takes
            .filter { $0.hasWords && $0.voiceLockSuppressed != true }
            .map { take in
                var audioData: Data?
                var audioExt: String?
                if let url = store.audioURL(for: take),
                   let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
                   size > 0, size <= includeAudioUpToBytes,
                   let data = try? LocalFile.read(url) {
                    audioData = data
                    audioExt = url.pathExtension.isEmpty ? "wav" : url.pathExtension.lowercased()
                }
                return ContinuityBundle.TakeItem(
                    id: take.id,
                    rambleID: take.rambleID,
                    createdAt: take.recordedAt,
                    duration: take.duration,
                    text: take.text,
                    shapedText: take.shapedText,
                    shapeRecipeID: take.shapeRecipeID,
                    momentFlags: take.momentFlags ?? [],
                    audioData: audioData,
                    audioFileExtension: audioExt
                )
            }

        let voiceLockMeta = voiceLockProfile.map { profile in
            ContinuityBundle.VoiceLockMetadata(
                enrolledSeconds: profile.enrolledSeconds,
                sampleCount: profile.sampleCount,
                prototypeCount: profile.prototypes.count,
                updatedAt: profile.updatedAt,
                profile: profile
            )
        }

        let payload = ContinuityBundle.Payload(
            sourcePlatform: "iOS",
            takes: items,
            dictionaryEntries: words.entries,
            snippets: words.snippets,
            voiceLock: voiceLockMeta
        )
        return try ContinuityBundle.write(payload, to: destinationURL)
    }

    /// Imports a local `.ramblepack` archive, verifying its SHA-256 checksum
    /// and deduplicating existing takes and dictionary entries.
    @discardableResult
    static func importPack(
        from fileURL: URL,
        into store: TakeStore,
        words: WordBook,
        onVoiceLockProfile: ((VoiceLockProfile) -> Bool)? = nil
    ) throws -> ImportReport {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }

        let decoded = try ContinuityBundle.read(from: fileURL)
        let payload = decoded.payload

        var takesAdded = 0
        for item in payload.takes {
            guard store.take(item.id) == nil else { continue }
            var audioFileName: String?
            if let audioData = item.audioData, !audioData.isEmpty {
                let ext = (item.audioFileExtension?.isEmpty == false) ? item.audioFileExtension! : "wav"
                let destination = store.newAudioURL(for: item.id, extension: ext)
                if (try? audioData.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
                    audioFileName = destination.lastPathComponent
                }
            }
            var take = Take(
                id: item.id,
                recordedAt: item.createdAt,
                duration: item.duration,
                text: item.text,
                state: item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .silent : .written,
                audioFileName: audioFileName,
                source: .microphone
            )
            take.rambleID = item.rambleID
            take.shapedText = item.shapedText
            take.shapeRecipeID = item.shapeRecipeID
            if !item.momentFlags.isEmpty {
                take.momentFlags = item.momentFlags
            }
            store.insert(take)
            takesAdded += 1
        }

        let wordResult = words.merge(bundle: DictionaryTransfer.BundleContent(
            replacements: payload.dictionaryEntries,
            snippets: payload.snippets
        ))

        var importedLock = false
        if let profile = payload.voiceLock?.profile, let onVoiceLockProfile {
            importedLock = onVoiceLockProfile(profile)
        }

        return ImportReport(
            takesAdded: takesAdded,
            wordsAdded: wordResult.added,
            wordsUpdated: wordResult.updated,
            voiceLockImported: importedLock,
            sha256Hex: decoded.sha256Hex
        )
    }
}
