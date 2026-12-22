import AppKit
import DictationCore
import Foundation
import LocalASR

/// Result returned when importing a local `.ramblepack` continuity bundle.
public struct ContinuityImportSummary: Sendable, Equatable {
    public let importedTakes: Int
    public let importedDictionaryEntries: Int
    public let importedSnippets: Int
    public let importedFlags: Int
    public let importedVoiceLockProfile: Bool
    /// The pack had takes, and nothing may be written to History now.
    public var historyIsOff = false

    public var message: String {
        let imported = L10n.tr(
            "Imported %@ takes, %@ words, %@ snippets, %@ flags.",
            String(describing: importedTakes),
            String(describing: importedDictionaryEntries),
            String(describing: importedSnippets),
            String(describing: importedFlags)
        )
        return historyIsOff
            ? imported + " " + L10n.tr("History is off, so no takes were added.")
            : imported
    }
}

extension AppState {

    // MARK: - #2 Infinite Unkillable Ramble (Pause + Crash Recovery)

    /// Intercepts Spacebar during hands-free dictation to pause/resume cleanly without
    /// typing a space character. Returns `true` when Spacebar was consumed.
    @discardableResult
    public func handleHandsFreeSpacebar(at now: Date = Date()) -> Bool {
        let decision = ramblePauseState.spacebarDecision(
            isHandsFreeMode: isHandsFreeActive,
            interceptSpacebar: true
        )
        switch decision {
        case .pauseRecording:
            // "Paused" is said only when the sound really stops being taken.
            guard controller?.setPaused(true) == true else { return false }
            _ = ramblePauseState.pause(at: now)
            isRamblePaused = true
            (overlay as? any OverlayModePresenting)?.setRamblePaused(true)
            updateCursorLandingOverlay()
            persistActiveRecoveryCheckpoint(at: now)
            return true
        case .resumeRecording:
            _ = controller?.setPaused(false)
            _ = ramblePauseState.resume(at: now)
            isRamblePaused = false
            (overlay as? any OverlayModePresenting)?.setRamblePaused(false)
            updateCursorLandingOverlay()
            persistActiveRecoveryCheckpoint(at: now)
            return true
        case .passThrough:
            return false
        }
    }

    public func toggleRamblePause(at now: Date = Date()) {
        guard dictationState == .listening,
              controller?.setPaused(!ramblePauseState.isPaused) == true
        else { return }
        _ = ramblePauseState.togglePause(at: now)
        isRamblePaused = ramblePauseState.isPaused
        (overlay as? any OverlayModePresenting)?.setRamblePaused(isRamblePaused)
        updateCursorLandingOverlay()
        persistActiveRecoveryCheckpoint(at: now)
    }

    /// Saves a live checkpoint (e.g. rolling preview update or periodic timer) for crash recovery.
    /// Completely bypassed when Ghost Mode is enabled.
    public func recordRecoveryCheckpoint(partialTranscript: String, at now: Date = Date()) {
        lastLivePreviewText = partialTranscript
        persistActiveRecoveryCheckpoint(at: now)
    }

    func beginRambleSessionTracking(at now: Date = Date()) {
        let sessionID = UUID()
        ramblePauseState.start(sessionID: sessionID, at: now)
        isRamblePaused = false
        lastLivePreviewText = nil
        activeMomentFlags = MomentFlagTimeline()
        (overlay as? any OverlayModePresenting)?.setRamblePaused(false)
        persistActiveRecoveryCheckpoint(at: now)
        startRecoveryCheckpointTimer()
    }

    func finishRambleSessionTracking(at now: Date = Date()) {
        stopRecoveryCheckpointTimer()
        let activeID = ramblePauseState.sessionID
        if ramblePauseState.isActive {
            _ = ramblePauseState.finish(at: now)
        }
        isRamblePaused = false
        (overlay as? any OverlayModePresenting)?.setRamblePaused(false)
        if let store = crashRecoveryDraftStore {
            try? store.markCleanFinish(id: activeID)
            reloadPendingRecoveryDrafts()
        }
    }

    func recordCanceledRambleDraftIfNeeded(at now: Date = Date()) {
        stopRecoveryCheckpointTimer()
        guard ramblePauseState.isActive else { return }
        let activeID = ramblePauseState.sessionID
        let snapshot = ramblePauseState.cancel(
            at: now,
            audioURL: nil,
            partialTranscript: lastLivePreviewText,
            targetBundleIdentifier: lockedOriginTarget?.bundleIdentifier ?? targetApplicationSnapshot()?.bundleIdentifier
        )
        isRamblePaused = false
        (overlay as? any OverlayModePresenting)?.setRamblePaused(false)

        guard mayWriteHistory, let store = crashRecoveryDraftStore else { return }
        // Nothing was heard yet: there would be nothing to give back.
        if let snapshot, hasLiveWords {
            let draft = CrashRecoveryDraft(
                id: snapshot.id,
                startedAt: ramblePauseState.startedAt ?? now,
                lastCheckpointAt: now,
                activeSpeechDuration: snapshot.activeSpeechDuration,
                pauseSpans: ramblePauseState.pauseSpans,
                audioRelativePath: nil,
                partialTranscript: snapshot.partialTranscript ?? "",
                targetBundleIdentifier: snapshot.targetBundleIdentifier,
                status: .canceledRecoverable
            )
            try? store.saveCheckpoint(draft, ghostMode: ghostModePolicy)
            try? store.markCanceledRecoverable(id: activeID, at: now)
        } else {
            try? store.markCleanFinish(id: activeID)
        }
        reloadPendingRecoveryDrafts()
    }

    /// Whether dictated words may be written down now. Drafts hold the same
    /// words as History, so the same two settings speak for both.
    var mayWriteHistory: Bool {
        historyRetention != .never && ghostModePolicy.allowsHistoryStoreWrite
    }

    private var hasLiveWords: Bool {
        lastLivePreviewText?.contains { !$0.isWhitespace } == true
    }

    func persistActiveRecoveryCheckpoint(at now: Date = Date()) {
        guard mayWriteHistory,
              hasLiveWords,
              ramblePauseState.isActive,
              let startedAt = ramblePauseState.startedAt,
              let store = crashRecoveryDraftStore else {
            return
        }
        let draft = CrashRecoveryDraft(
            id: ramblePauseState.sessionID,
            startedAt: startedAt,
            lastCheckpointAt: now,
            activeSpeechDuration: ramblePauseState.activeSpeechDuration(asOf: now),
            pauseSpans: ramblePauseState.pauseSpans,
            audioRelativePath: nil,
            partialTranscript: lastLivePreviewText ?? "",
            targetBundleIdentifier: lockedOriginTarget?.bundleIdentifier ?? targetApplicationSnapshot()?.bundleIdentifier,
            status: .inProgress
        )
        try? store.saveCheckpoint(draft, ghostMode: ghostModePolicy)
    }

    func reloadPendingRecoveryDrafts() {
        guard let store = crashRecoveryDraftStore else {
            pendingRecoveryDrafts = []
            return
        }
        // A draft lives no longer than the take it would have become.
        if historyRetention == .never {
            try? store.removeAll()
        } else if let maxAge = historyRetention.maxAgeSeconds {
            try? store.prune(olderThan: Date().addingTimeInterval(-maxAge))
        }
        try? store.removeEmpty()
        let activeIDs: Set<UUID> = ramblePauseState.isActive ? [ramblePauseState.sessionID] : []
        pendingRecoveryDrafts = store.pendingRecoveryDrafts(
            excludingActiveIDs: activeIDs,
            includeCanceled: true
        )
    }

    /// The session's words so far were saved before Ghost Mode came on. They
    /// go: from here on the take leaves nothing behind.
    func forgetActiveRecoveryCheckpoint() {
        guard ramblePauseState.isActive, let store = crashRecoveryDraftStore else { return }
        try? store.markCleanFinish(id: ramblePauseState.sessionID)
        reloadPendingRecoveryDrafts()
    }

    /// Restores an interrupted or accidentally canceled ramble draft into History
    /// (and copies it to this Mac's clipboard if text exists).
    public func restoreRecoveryDraft(_ draft: CrashRecoveryDraft) {
        let trimmed = draft.partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        var isInHistory = false
        if !trimmed.isEmpty {
            if let historyStore, mayWriteHistory,
               let updated = try? historyStore.record(
                   text: trimmed,
                   audio: nil,
                   limit: historyLimit,
                   date: draft.lastCheckpointAt,
                   durationSeconds: draft.activeSpeechDuration > 0 ? draft.activeSpeechDuration : nil
               ) {
                history = updated
                isInHistory = true
            }
            do {
                try copyText(trimmed)
            } catch where !isInHistory {
                // In neither place, so the draft is still the only copy.
                notify(DictationNotice(kind: .failure, message: error.localizedDescription))
                return
            } catch {}
        }
        if let store = crashRecoveryDraftStore {
            try? store.remove(id: draft.id)
        }
        reloadPendingRecoveryDrafts()
        notify(DictationNotice(
            kind: .info,
            message: trimmed.isEmpty
                ? L10n.tr("Recovered draft cleared.")
                : isInHistory
                    ? L10n.tr("Recovered draft restored to History and copied to this Mac.")
                    : L10n.tr("Copied to this Mac only.")
        ))
    }

    public func dismissRecoveryDraft(_ draft: CrashRecoveryDraft) {
        if let store = crashRecoveryDraftStore {
            try? store.remove(id: draft.id)
        }
        reloadPendingRecoveryDrafts()
    }

    private func startRecoveryCheckpointTimer() {
        stopRecoveryCheckpointTimer()
        recoveryCheckpointTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, self.dictationState == .listening else { break }
                self.persistActiveRecoveryCheckpoint()
            }
        }
    }

    func stopRecoveryCheckpointTimer() {
        recoveryCheckpointTask?.cancel()
        recoveryCheckpointTask = nil
    }

    // MARK: - #4 Audio Routing Policy (A2DP Shield) & #5 Whisper Mode DSP

    public var audioRoutingPolicy: AudioRoutingPolicy {
        AudioRoutingPolicy(
            protectBluetoothA2DP: protectBluetoothA2DP,
            preferExternalMicOverBuiltIn: true,
            pinnedInputDeviceID: inputDeviceUID
        )
    }

    public var activeWhisperCalibration: WhisperCalibration {
        whisperModeEnabled ? .whisper : .standard
    }

    /// Applies pre-roll prepending (when enabled) and `WhisperGainProcessor`
    /// (when Whisper Mode is enabled) directly before on-device recognition.
    public func preprocessAudioForRecognition(_ samples: [Float]) -> [Float] {
        let withPreRoll = preRollCoordinator.prependToTake(samples)
        guard whisperModeEnabled else {
            lastWhisperReport = nil
            return withPreRoll
        }
        let processed = WhisperGainProcessor.process(withPreRoll, calibration: .whisper)
        lastWhisperReport = processed.report
        return processed.samples
    }

    // MARK: - #6 Zero-Config Git Repo Context (`@file` + Spoken Shell Idioms)

    /// Ordered vocabulary merged via `DynamicVocabularyPriority`:
    /// personal dictionary → active repo context → focused field context.
    public var effectiveRecognitionVocabulary: [String] {
        let userTerms = Self.vocabularyTerms(from: replacements)
        let repoTerms = useRepoContext ? (activeRepoContext?.allBoostTerms ?? []) : []
        return DynamicVocabularyPriority.merge(
            userDictionary: userTerms,
            repoContext: repoTerms,
            fieldContext: activeFieldContextTerms
        )
    }

    /// Scans the active coding target's git repository strictly into RAM.
    /// Never persists or logs any paths or terms.
    ///
    /// The walk runs beside the take: up to 3,000 files took 75 to 160 ms here,
    /// and on the main thread that held back the overlay, the key release and
    /// the engine's warm-up at the start of every take in a terminal. The names
    /// are read when the take ends. A take that ends first goes without them.
    @discardableResult
    public func refreshRepoContext(
        for target: TargetApplication?,
        workingDirectory: URL? = nil
    ) -> Task<Void, Never>? {
        guard useRepoContext, RepoContextResolver.isCodingTarget(target),
              let directory = workingDirectory ?? RepoContextResolver.focusedDocumentDirectory(for: target)
        else {
            clearRepoContext()
            return nil
        }
        repoContextScan?.cancel()
        let scan = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                RepoContextResolver.scanIfRepository(at: directory)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.activeRepoContext = snapshot
            self.publishVocabulary()
        }
        repoContextScan = scan
        return scan
    }

    public func clearRepoContext() {
        repoContextScan?.cancel()
        repoContextScan = nil
        guard activeRepoContext != nil else { return }
        activeRepoContext = nil
        publishVocabulary()
    }

    /// Applies deterministic coding/roadmap post-processing (`SpokenShellIdioms` +
    /// `RepoAtFileFormatter`) for a given target without touching non-coding apps.
    public func applyRoadmapPostProcessing(to text: String, target: TargetApplication?) -> String {
        guard toneProfilePolicy.profile(for: target) != .literal else { return text }
        let category = PromptModePolicy.category(for: target)
        var working = text
        if formatSpokenShellIdioms {
            working = SpokenShellIdioms.normalize(working, category: category)
        }
        if useRepoContext,
           (category == .terminal || category == .codeEditor),
           let snapshot = activeRepoContext {
            working = RepoAtFileFormatter.format(working, snapshot: snapshot)
        }
        return working
    }

    // MARK: - #8 Rolling Ramble ('Continue / Append to Last Take')

    public var latestContinuableEntry: HistoryEntry? {
        guard let latest = history.first(where: { !$0.text.isEmpty }),
              canContinueHistoryEntry(latest)
        else { return nil }
        return latest
    }

    public func canContinueHistoryEntry(_ entry: HistoryEntry, at now: Date = Date()) -> Bool {
        let chain = rollingChain(for: entry)
        return rollingRamblePolicy.canContinue(chain, at: now)
    }

    /// Arms the next dictation to append onto `entry` (or the latest continuable take)
    /// and starts hands-free recording immediately when ready.
    public func beginContinueLastTake(entry: HistoryEntry? = nil) {
        guard let target = entry ?? latestContinuableEntry else {
            notify(DictationNotice(kind: .info, message: L10n.tr("No recent take available to continue.")))
            return
        }
        // Armed only together with its own take: left armed, it would swallow
        // the next ordinary one.
        guard dictationState == .idle, isDictationReady else { return }
        continuingHistoryEntryID = target.id
        controller?.begin(
            handsFree: true,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady
        )
    }

    @discardableResult
    public func appendSegmentToHistoryEntry(
        _ entry: HistoryEntry,
        transcript: String,
        duration: TimeInterval,
        audio: URL? = nil,
        words: [WordTimestamp] = [],
        voiceLockDeviceKey: String? = nil,
        at now: Date = Date()
    ) -> Bool {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let existing = rollingChain(for: entry)
        let result = rollingRamblePolicy.continueOrStart(
            existing: existing,
            createdAt: now,
            duration: duration,
            transcript: trimmed,
            forceContinue: true
        )
        let combined = result.chain.combinedTranscript
        guard let historyStore, ghostModePolicy.allowsHistoryStoreWrite else { return false }
        do {
            // The words and their sound go in together or not at all: a take
            // whose added part cannot be played or recognized again has lost it.
            if let audio {
                history = try historyStore.append(
                    text: combined, audio: audio, words: words,
                    voiceLockDeviceKey: voiceLockDeviceKey, to: entry
                )
            } else {
                history = try historyStore.replaceText(combined, for: entry)
            }
        } catch {
            return false
        }
        rollingChainsByHistoryID[entry.id] = result.chain
        // Made from the shorter text, so it no longer speaks for this take.
        shapedRambles[entry.id] = nil
        continuingHistoryEntryID = nil
        return true
    }

    private func rollingChain(for entry: HistoryEntry) -> RollingRambleChain {
        // The words in History are the ones that count: they may have been
        // corrected, or recognized again, since the last part.
        if let existing = rollingChainsByHistoryID[entry.id] {
            return existing.holding(entry.text)
        }
        let initial = RambleSegment(
            id: entry.id,
            index: 0,
            createdAt: entry.date,
            duration: entry.durationSeconds ?? 0,
            transcript: entry.text,
            audioRelativePath: entry.audioFileName
        )
        return RollingRambleChain(rambleID: entry.id, segments: [initial], joinStyle: rollingRamblePolicy.joinStyle)
    }

    // MARK: - #9 Two-Layer Ramble: Clean Verbatim + Local 'Shape It' Recipes

    public func activeText(for entry: HistoryEntry) -> String {
        shapedRambles[entry.id]?.activeText ?? entry.text
    }

    public func shapeHistoryEntry(_ entry: HistoryEntry, recipe: ShapeRecipe?) {
        Task { @MainActor [weak self] in
            await self?.shapeHistoryEntryAsync(entry, recipe: recipe)
        }
    }

    public func shapeHistoryEntryAsync(_ entry: HistoryEntry, recipe: ShapeRecipe?) async {
        let original = shapedRambles[entry.id]?.original ?? entry.text
        guard let recipe else {
            shapedRambles[entry.id] = ShapedRamble(original: original).revertingToOriginal()
            return
        }
        shapingEntryID = entry.id
        defer { if shapingEntryID == entry.id { shapingEntryID = nil } }
        let shaped = await RambleShaper.shape(original, recipe: recipe, intelligence: intelligence)
        shapedRambles[entry.id] = shaped
    }

    // MARK: - #10 Zero-Cloud Continuity Pack (`.ramblepack`)

    public func buildContinuityBundlePayload(
        maxTakes: Int = 50,
        includeAudio: Bool = false
    ) -> ContinuityBundle.Payload {
        let takes: [ContinuityBundle.TakeItem] = history.prefix(maxTakes).map { entry in
            let shaped = shapedRambles[entry.id]
            let flags = momentFlags(for: entry.id)
            var audioData: Data? = nil
            var audioExt: String? = nil
            if includeAudio,
               let url = historyAudioURL(for: entry),
               let data = FileManager.default.contents(atPath: url.path) {
                audioData = data
                audioExt = url.pathExtension.isEmpty ? "wav" : url.pathExtension
            }
            return ContinuityBundle.TakeItem(
                id: entry.id,
                rambleID: rollingChainsByHistoryID[entry.id]?.rambleID,
                createdAt: entry.date,
                duration: entry.durationSeconds ?? 0,
                text: shaped?.original ?? entry.text,
                shapedText: shaped?.shaped,
                shapeRecipeID: shaped?.recipeID,
                language: entry.language,
                momentFlags: flags,
                audioData: audioData,
                audioFileExtension: audioExt
            )
        }

        let voiceLockMeta: ContinuityBundle.VoiceLockMetadata? = voiceLockProfile.map { profile in
            ContinuityBundle.VoiceLockMetadata(
                enrolledSeconds: profile.enrolledSeconds,
                sampleCount: profile.sampleCount,
                prototypeCount: profile.prototypes.count,
                updatedAt: profile.updatedAt,
                profile: profile
            )
        }

        return ContinuityBundle.Payload(
            sourcePlatform: "macOS",
            takes: takes,
            dictionaryEntries: replacements,
            snippets: snippets,
            voiceLock: voiceLockMeta
        )
    }

    @discardableResult
    public func exportContinuityBundle(to url: URL, includeAudio: Bool = false) throws -> String {
        let payload = buildContinuityBundlePayload(includeAudio: includeAudio)
        return try ContinuityBundle.write(payload, to: url)
    }

    @discardableResult
    public func importContinuityBundle(from url: URL) throws -> ContinuityImportSummary {
        let decoded = try ContinuityBundle.read(from: url)
        let payload = decoded.payload

        // 1. Merge dictionary entries without duplicating existing pairs
        var existingPairs = Set(replacements.map { "\($0.spoken.lowercased())=>\($0.written)" })
        var importedDict = 0
        for entry in payload.dictionaryEntries {
            let key = "\(entry.spoken.lowercased())=>\(entry.written)"
            guard existingPairs.insert(key).inserted else { continue }
            addDictionaryWord(written: entry.written, heardAs: entry.spoken == entry.written ? "" : entry.spoken)
            importedDict += 1
        }

        // 2. Merge voice snippets without duplicating triggers
        var existingTriggers = Set(snippets.map { $0.trigger.lowercased() })
        var importedSnippets = 0
        for snippet in payload.snippets {
            guard existingTriggers.insert(snippet.trigger.lowercased()).inserted else { continue }
            addSnippet(trigger: snippet.trigger, expansion: snippet.expansion)
            importedSnippets += 1
        }

        // 3. Merge takes + moment flags
        var importedTakes = 0
        var importedFlags = 0
        let takesHistory = historyStore != nil && mayWriteHistory

        if let historyStore, takesHistory {
            func signature(_ text: String, _ date: Date) -> String {
                "\(text)|\(Int(date.timeIntervalSince1970))"
            }
            // The same take may be here under another id, from a pack an
            // earlier version read.
            var home = Dictionary(
                history.map { (signature($0.text, $0.date), $0.id) }, uniquingKeysWith: { first, _ in first }
            )
            var fresh: [HistoryEntry] = []
            for take in payload.takes {
                let text = take.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = signature(text, take.createdAt)
                guard home[key] == nil else { continue }
                home[key] = take.id
                fresh.append(HistoryEntry(
                    id: take.id,
                    date: take.createdAt,
                    text: text,
                    audioFileName: nil,
                    durationSeconds: take.duration > 0 ? take.duration : nil,
                    language: take.language
                ))
            }
            let merged = try historyStore.merge(fresh, limit: historyLimit, maxAge: historyRetention.maxAgeSeconds)
            history = merged.entries
            importedTakes = merged.added.count

            let here = Set(history.map(\.id))
            for take in payload.takes where !take.momentFlags.isEmpty {
                let text = take.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let id = home[signature(text, take.createdAt)], here.contains(id) else { continue }
                var timeline = momentFlagsByItemID[id] ?? MomentFlagTimeline()
                for flag in take.momentFlags
                where !timeline.flags.contains(where: { $0.offsetSeconds == flag.offsetSeconds && $0.label == flag.label }) {
                    _ = timeline.addFlag(at: flag.offsetSeconds, label: flag.label, createdAt: flag.createdAt)
                    importedFlags += 1
                }
                momentFlagsByItemID[id] = timeline
            }
        }
        if importedFlags > 0 {
            persistMomentFlags()
        }

        // 4. Adopt Voice Lock profile if local Mac doesn't have one yet
        var adoptedVoiceLock = false
        if voiceLockProfile == nil, let incomingProfile = payload.voiceLock?.profile, let vlStore = voiceLockStore {
            try? vlStore.save(incomingProfile)
            voiceLockProfiles = vlStore.loadAll()
            voiceLockProfile = vlStore.load()
            adoptedVoiceLock = true
        }

        return ContinuityImportSummary(
            importedTakes: importedTakes,
            importedDictionaryEntries: importedDict,
            importedSnippets: importedSnippets,
            importedFlags: importedFlags,
            importedVoiceLockProfile: adoptedVoiceLock,
            historyIsOff: !takesHistory && !payload.takes.isEmpty
        )
    }

    // MARK: - #11 Local Markdown / Obsidian Vault Auto-Drop

    public func chooseMarkdownVaultDirectory(_ url: URL) {
        guard url.isFileURL else { return }
        markdownVaultPath = url.path
        defaults.set(url.path, forKey: RoadmapKeys.markdownVaultPath)
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(bookmark, forKey: RoadmapKeys.markdownVaultBookmark)
        }
    }

    public func clearMarkdownVaultDirectory() {
        markdownVaultPath = nil
        markdownVaultEnabled = false
        defaults.removeObject(forKey: RoadmapKeys.markdownVaultPath)
        defaults.removeObject(forKey: RoadmapKeys.markdownVaultBookmark)
    }

    @discardableResult
    public func autoDropToMarkdownVault(entry: HistoryEntry) -> URL? {
        guard markdownVaultEnabled,
              ghostModePolicy.allowsMarkdownVaultWrite,
              let vaultURL = resolvedMarkdownVaultURL() else {
            return nil
        }
        let scoped = vaultURL.startAccessingSecurityScopedResource()
        defer { if scoped { vaultURL.stopAccessingSecurityScopedResource() } }

        let shaped = shapedRambles[entry.id]
        let vaultEntry = MarkdownVaultEntry(
            id: entry.id,
            createdAt: entry.date,
            text: shaped?.original ?? entry.text,
            shapedText: shaped?.shaped,
            shapeRecipeID: shaped?.recipeID,
            durationSeconds: entry.durationSeconds ?? 0,
            language: entry.language,
            mode: (entry.appCategory ?? .unknown).defaultMode,
            momentFlags: momentFlags(for: entry.id),
            audioLink: entry.audioFileName
        )
        let writer = MarkdownVaultWriter(vaultDirectory: vaultURL, config: markdownVaultConfig)
        let written = try? writer.write(vaultEntry, ghostMode: ghostModePolicy)
        if let written { lastVaultExportURL = written }
        return written
    }

    @discardableResult
    public func autoDropMeetingToMarkdownVault(recordingID: UUID) -> URL? {
        guard markdownVaultEnabled,
              ghostModePolicy.allowsMarkdownVaultWrite,
              let vaultURL = resolvedMarkdownVaultURL(),
              let metadata = recordings.first(where: { $0.id == recordingID }) ?? meetingStore?.metadata(for: recordingID) else {
            return nil
        }
        let utterances = loadedTranscripts[recordingID] ?? meetingStore?.transcript(for: recordingID)?.utterances ?? []
        let turns = utterances.filter { !$0.isFailed }.map { utterance in
            MarkdownVaultSpeakerTurn(
                speaker: MeetingTranscriptFormatter.speakerDisplayName(for: utterance, speakerNames: metadata.speakerNames),
                startSeconds: utterance.start,
                text: utterance.text
            )
        }
        let plainText = MeetingTranscriptFormatter.plainText(
            utterances,
            speakers: !metadata.isImported,
            speakerNames: metadata.speakerNames
        )
        let scoped = vaultURL.startAccessingSecurityScopedResource()
        defer { if scoped { vaultURL.stopAccessingSecurityScopedResource() } }

        let vaultEntry = MarkdownVaultEntry(
            id: metadata.id,
            createdAt: metadata.startedAt,
            title: metadata.title ?? RecordingsPlaceholder.defaultTitle(for: metadata.startedAt),
            text: plainText,
            shapedText: metadata.summary?.markdown,
            durationSeconds: metadata.duration,
            mode: .prose,
            speakerTurns: turns,
            momentFlags: momentFlags(for: metadata.id),
            tags: metadata.isMeeting ? ["meeting"] : ["recording"]
        )
        let writer = MarkdownVaultWriter(vaultDirectory: vaultURL, config: markdownVaultConfig)
        let written = try? writer.write(vaultEntry, ghostMode: ghostModePolicy)
        if let written { lastVaultExportURL = written }
        return written
    }

    private func resolvedMarkdownVaultURL() -> URL? {
        if let bookmark = defaults.data(forKey: RoadmapKeys.markdownVaultBookmark) {
            var stale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmark,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), resolved.isFileURL {
                return resolved
            }
        }
        guard let path = markdownVaultPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // MARK: - #12 Cursor Landing Dot & Target-App Lock + #17 Pin Background Target

    public func lockOriginTargetIfNeeded(_ target: TargetApplication?) {
        guard targetAppLockEnabled, let target else { return }
        // Strip the per-field focus closure when explicitly locking onto an origin app
        // so reading another window mid-ramble still lands safely back in the locked app.
        lockedOriginTarget = TargetApplication(
            bundleIdentifier: target.bundleIdentifier,
            processIdentifier: target.processIdentifier,
            localizedName: target.localizedName
        )
    }

    public func clearLockedOriginTarget() {
        lockedOriginTarget = nil
    }

    public func pinTargetApplication(_ target: TargetApplication?) {
        guard let target, let bundleID = target.bundleIdentifier, !bundleID.isEmpty else {
            pinnedTargetApp = nil
            return
        }
        pinnedTargetApp = PinnedTargetApp(
            bundleIdentifier: bundleID,
            displayName: target.localizedName ?? bundleID,
            processIdentifier: target.processIdentifier
        )
    }

    public func pinFrontmostApplication() {
        let candidate = targetApplicationSnapshot()
        guard let candidate, candidate.bundleIdentifier != Bundle.main.bundleIdentifier else {
            notify(DictationNotice(kind: .info, message: L10n.tr("Focus another app first to pin it as your target.")))
            return
        }
        pinTargetApplication(candidate)
        if let name = pinnedTargetApp?.displayName {
            notify(DictationNotice(kind: .info, message: L10n.tr("Pinned target app: %@", name)))
        }
    }

    public func unpinTargetApplication() {
        pinnedTargetApp = nil
    }

    public func setSendItEnabled(_ enabled: Bool, forBundleIdentifier bundleID: String) {
        var next = sendItPolicy
        next.setEnabled(enabled, forBundleIdentifier: bundleID)
        sendItPolicy = next
    }

    /// Resolves destination app in precedence order:
    /// 1. Explicit Target-App Lock origin captured at start of current ramble
    /// 2. User-pinned background target app (when running & active)
    /// 3. Current frontmost application
    public func resolvedDestinationTarget(
        frontmost: TargetApplication?,
        isPinnedRunning: Bool? = nil,
        now: Date = Date()
    ) -> TargetApplication? {
        if targetAppLockEnabled, let lockedOriginTarget {
            return lockedOriginTarget
        }
        return PinnedTargetResolver.resolve(
            pinned: pinnedTargetApp, frontmost: frontmost, isPinnedRunning: isPinnedRunning, now: now
        )
    }

    func updateCursorLandingOverlay() {
        guard cursorLandingDotEnabled, let presenter = cursorLandingPresenter else {
            cursorLandingPresenter?.hide()
            return
        }
        let target = lockedOriginTarget ?? resolvedDestinationTarget(frontmost: targetApplicationSnapshot())
        switch dictationState {
        case .listening:
            let state: CursorLandingVisualState = isRamblePaused
                ? .paused(isTargetLocked: targetAppLockEnabled && lockedOriginTarget != nil)
                : .recording(isTargetLocked: targetAppLockEnabled && lockedOriginTarget != nil)
            presenter.update(state: state, target: target)
        case .preparing, .transcribing, .inserting, .idle:
            presenter.hide()
        }
    }

    // MARK: - #14 Live Hybrid Meeting Notepad

    public func meetingNotes(for recordingID: UUID) -> [ManualNoteBullet] {
        meetingNotesByRecordingID[recordingID] ?? []
    }

    public func loadMeetingNotes(for recordingID: UUID) {
        guard let url = meetingNotesFileURL(for: recordingID),
              let data = FileManager.default.contents(atPath: url.path),
              let decoded = try? JSONDecoder().decode([ManualNoteBullet].self, from: data) else {
            return
        }
        meetingNotesByRecordingID[recordingID] = decoded
    }

    public func addManualNoteBullet(
        _ text: String,
        for recordingID: UUID,
        offsetSeconds: TimeInterval? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let bullet = ManualNoteBullet(text: trimmed, offsetSeconds: offsetSeconds)
        var list = meetingNotesByRecordingID[recordingID] ?? []
        list.append(bullet)
        meetingNotesByRecordingID[recordingID] = list
        persistMeetingNotes(list, for: recordingID)
    }

    public func removeManualNoteBullet(id: UUID, for recordingID: UUID) {
        guard var list = meetingNotesByRecordingID[recordingID] else { return }
        list.removeAll { $0.id == id }
        meetingNotesByRecordingID[recordingID] = list
        persistMeetingNotes(list, for: recordingID)
    }

    @discardableResult
    public func blendMeetingNotes(for recordingID: UUID) -> HybridMeetingNotesBlender.BlendedNotes {
        let bullets = meetingNotes(for: recordingID)
        let flags = momentFlags(for: recordingID)
        let utterances = loadedTranscripts[recordingID]
            ?? meetingStore?.transcript(for: recordingID)?.utterances
            ?? (liveRecording?.id == recordingID ? liveTranscript : [])
        let metadata = recordings.first(where: { $0.id == recordingID }) ?? meetingStore?.metadata(for: recordingID)
        let blended = HybridMeetingNotesBlender.blend(
            manualBullets: bullets,
            flags: flags,
            utterances: utterances,
            speakerNames: metadata?.speakerNames ?? [:]
        )
        blendedNotesByRecordingID[recordingID] = blended
        return blended
    }

    private func meetingNotesFileURL(for recordingID: UUID) -> URL? {
        guard let store = meetingStore else { return nil }
        let dir = store.isPublished(recordingID)
            ? store.directory(for: recordingID)
            : store.incompleteDirectory(for: recordingID)
        return dir.appending(path: "notes.json", directoryHint: .notDirectory)
    }

    private func persistMeetingNotes(_ bullets: [ManualNoteBullet], for recordingID: UUID) {
        guard ghostModePolicy.allowsAnyDiskPersistence,
              let url = meetingNotesFileURL(for: recordingID) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(bullets) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - #19 Offline Translate Mode

    public func translateHistoryEntry(_ entry: HistoryEntry, to targetLanguage: String? = nil) {
        Task { @MainActor [weak self] in
            await self?.translateHistoryEntryAsync(entry, to: targetLanguage)
        }
    }

    public func translateHistoryEntryAsync(_ entry: HistoryEntry, to targetLanguage: String? = nil) async {
        let language = targetLanguage ?? translateTargetLanguage
        let sourceText = activeText(for: entry)
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        translationStatusMessage = nil
        do {
            let translated = try await offlineTranslator.translate(sourceText, targetLanguageCode: language)
            translatedTexts[entry.id] = translated
            translationStatusMessage = nil
        } catch {
            translationStatusMessage = error.localizedDescription
        }
    }

    public func recordTranslatedText(_ translated: String, for entryID: UUID) {
        translatedTexts[entryID] = translated
        translationStatusMessage = nil
    }

    // MARK: - #20 Local Ramble Telemetry

    public func recordRambleStats(
        text: String,
        audioSeconds: TimeInterval,
        wasNoisyVoiceLockRescue: Bool = false
    ) {
        guard ghostModePolicy.allowsStatsStoreWrite,
              let store = rambleStatsStore else { return }
        let words = RambleTakeMetrics.countWords(in: text)
        guard words > 0 || audioSeconds > 0 else { return }
        let metrics = RambleTakeMetrics(
            wordCount: words,
            audioSeconds: max(0, audioSeconds),
            wasNoisyVoiceLockRescue: wasNoisyVoiceLockRescue
        )
        if let updated = try? store.record(metrics, ghostMode: ghostModePolicy) {
            rambleStats = updated
        }
    }

    public func resetRambleStats() {
        try? rambleStatsStore?.reset()
        rambleStats = RambleStatsSnapshot()
    }

    // MARK: - #21 Moment Flags (`⌘M` + Waveform Markers)

    public func momentFlags(for id: UUID) -> [MomentFlag] {
        momentFlagsByItemID[id]?.flags ?? []
    }

    @discardableResult
    public func dropMomentFlag(
        label: String? = nil,
        at explicitOffset: TimeInterval? = nil,
        itemID: UUID? = nil
    ) -> MomentFlag? {
        if let itemID {
            let offset = explicitOffset ?? (liveRecording?.id == itemID ? liveDuration : 0)
            var timeline = momentFlagsByItemID[itemID] ?? MomentFlagTimeline()
            let flag = timeline.addFlag(at: offset, label: label)
            momentFlagsByItemID[itemID] = timeline
            persistMomentFlags()
            return flag
        }

        if let live = liveRecording, meetingState == .recording || meetingState == .paused {
            let offset = explicitOffset ?? liveDuration
            var timeline = momentFlagsByItemID[live.id] ?? MomentFlagTimeline()
            let flag = timeline.addFlag(at: offset, label: label)
            momentFlagsByItemID[live.id] = timeline
            persistMomentFlags()
            notify(DictationNotice(
                kind: .info,
                message: L10n.tr("Flagged moment at %@", flag.formattedTimestamp)
            ))
            return flag
        }

        if dictationState == .listening {
            let offset = explicitOffset ?? ramblePauseState.activeSpeechDuration(asOf: Date())
            let flag = activeMomentFlags.addFlag(at: offset, label: label)
            return flag
        }

        return nil
    }

    public func removeMomentFlag(id flagID: UUID, from itemID: UUID) {
        guard var timeline = momentFlagsByItemID[itemID] else { return }
        timeline.remove(id: flagID)
        momentFlagsByItemID[itemID] = timeline
        persistMomentFlags()
    }

    func attachActiveMomentFlags(to historyEntryID: UUID) {
        guard !activeMomentFlags.flags.isEmpty else { return }
        momentFlagsByItemID[historyEntryID] = activeMomentFlags
        activeMomentFlags = MomentFlagTimeline()
        persistMomentFlags()
    }

    /// Flags of an added part, moved behind what the take already held.
    func appendActiveMomentFlags(to historyEntryID: UUID, after base: TimeInterval) {
        guard !activeMomentFlags.flags.isEmpty else { return }
        var timeline = momentFlagsByItemID[historyEntryID] ?? MomentFlagTimeline()
        for flag in activeMomentFlags.flags {
            timeline.addFlag(at: base + flag.offsetSeconds, label: flag.label, createdAt: flag.createdAt)
        }
        momentFlagsByItemID[historyEntryID] = timeline
        activeMomentFlags = MomentFlagTimeline()
        persistMomentFlags()
    }

    func loadMomentFlags() {
        guard let url = momentFlagsFileURL,
              let data = FileManager.default.contents(atPath: url.path) else {
            momentFlagsByItemID = [:]
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let raw = try? decoder.decode([String: MomentFlagTimeline].self, from: data) {
            var mapped: [UUID: MomentFlagTimeline] = [:]
            for (key, value) in raw {
                if let id = UUID(uuidString: key) { mapped[id] = value }
            }
            momentFlagsByItemID = mapped
        }
    }

    /// The flags of deleted takes and recordings go with them, in Ghost Mode too.
    func forgetMomentFlags(of ids: [UUID]) {
        let before = momentFlagsByItemID.count
        for id in ids { momentFlagsByItemID[id] = nil }
        if momentFlagsByItemID.count != before { persistMomentFlags(evenInGhostMode: true) }
    }

    func persistMomentFlags(evenInGhostMode: Bool = false) {
        guard evenInGhostMode || ghostModePolicy.allowsAnyDiskPersistence,
              let url = momentFlagsFileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var raw: [String: MomentFlagTimeline] = [:]
        for (id, timeline) in momentFlagsByItemID where !timeline.flags.isEmpty {
            raw[id.uuidString] = timeline
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(raw) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - #22 'Ask My Rambles' Local Semantic Recall

    public func buildRecallIndex() -> LocalRambleRecallIndex {
        var documents: [RecallDocument] = []
        documents.reserveCapacity(history.count + recordings.count)

        for entry in history where !entry.text.isEmpty {
            documents.append(recallDocument(for: entry, words: nil))
        }

        for recording in recordings {
            let utterances = loadedTranscripts[recording.id]
                ?? meetingStore?.transcript(for: recording.id)?.utterances
                ?? []
            guard !utterances.isEmpty else { continue }
            let validUtterances = utterances.filter { !$0.isFailed && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !validUtterances.isEmpty else { continue }
            let fullText = validUtterances.map(\.text).joined(separator: " ")
            var spans: [WordTimeSpan] = []
            for utt in validUtterances {
                let words = utt.text.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !words.isEmpty else { continue }
                let step = max(0.05, (utt.end - utt.start) / Double(words.count))
                for (idx, word) in words.enumerated() {
                    let s = utt.start + Double(idx) * step
                    spans.append(WordTimeSpan(word: word, startSeconds: s, endSeconds: min(utt.end, s + step)))
                }
            }
            documents.append(RecallDocument(
                id: recording.id,
                kind: recording.isMeeting ? .meeting : .voiceNote,
                title: recording.title ?? RecordingsPlaceholder.defaultTitle(for: recording.startedAt),
                createdAt: recording.startedAt,
                durationSeconds: recording.duration,
                text: fullText,
                wordSpans: spans,
                audioReference: recording.id.uuidString
            ))
        }

        return LocalRambleRecallIndex(documents: documents)
    }

    private func recallDocument(for entry: HistoryEntry, words: [WordTimestamp]?) -> RecallDocument {
        RecallDocument(
            id: entry.id,
            kind: .dictation,
            title: entry.appName,
            createdAt: entry.date,
            durationSeconds: entry.durationSeconds ?? 0,
            text: entry.text,
            wordSpans: (words ?? []).map {
                WordTimeSpan(word: $0.text, startSeconds: $0.start, endSeconds: $0.end)
            },
            audioReference: entry.audioFileName
        )
    }

    public func askMyRambles(_ question: String, limit: Int = 8) -> (summary: String, hits: [RecallHit]) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", []) }
        let found = buildRecallIndex().search(query: trimmed, limit: limit, maxCitationsPerHit: 3)
        // The words find the takes; the time each was said is read only for
        // the few that were found.
        let foundIDs = Set(found.map(\.documentID))
        let timed = LocalRambleRecallIndex(documents: history.filter { foundIDs.contains($0.id) }.compactMap { entry in
            guard let words = historyStore?.words(for: entry), !words.isEmpty else { return nil }
            return recallDocument(for: entry, words: words)
        })
        let citations = Dictionary(
            timed.search(query: trimmed, limit: limit, maxCitationsPerHit: 3).map { ($0.documentID, $0.citations) },
            uniquingKeysWith: { first, _ in first }
        )
        let hits = found.map { hit in
            RecallHit(
                documentID: hit.documentID,
                kind: hit.kind,
                title: hit.title,
                createdAt: hit.createdAt,
                score: hit.score,
                bm25Score: hit.bm25Score,
                ngramCosineScore: hit.ngramCosineScore,
                citations: citations[hit.documentID] ?? hit.citations
            )
        }
        return (LocalRambleRecallIndex.summary(of: Array(hits.prefix(5))), hits)
    }

    // MARK: - #23 Ghost Mode & #40 Hardware Triggers

    public var ghostModePolicy: GhostModePolicy {
        GhostModePolicy(isEnabled: ghostModeEnabled)
    }

    public var ghostModeAuditStatus: PersistenceAuditStatus {
        ghostModePolicy.auditStatus(persistedBytesDuringSession: ghostModePersistedBytes)
    }

    func handleHardwareTriggerCommand(_ command: HardwareTriggerCommand) {
        switch command {
        case .ignore:
            break
        case let .start(mode, handsFree):
            guard dictationState == .idle, explainIfNotReady() else { return }
            activeActionMode = mode
            controller?.begin(
                handsFree: handsFree,
                isEnabled: isDictationReady,
                isModelReady: modelState.isReady
            )
        case .stop:
            stopCurrentRecording()
        }
    }

    func handleShapeDictationShortcut() {
        if dictationState == .listening || dictationState == .preparing {
            stopCurrentRecording()
            return
        }
        guard explainIfNotReady() else { return }
        activeActionMode = .shapeOrCommand
        controller?.begin(
            handsFree: true,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady
        )
    }

    /// Test helper reloading persisted history entries from disk into memory.
    func reloadHistoryForTests() {
        guard let historyStore else { return }
        history = historyStore.load()
    }
}

enum RoadmapKeys {
    static let protectBluetoothA2DP = "protectBluetoothA2DP"
    static let autoPauseMedia = "autoPauseMedia"
    static let preRollEnabled = "preRollEnabled"
    static let whisperModeEnabled = "whisperModeEnabled"
    static let useRepoContext = "useRepoContext"
    static let formatSpokenShellIdioms = "formatSpokenShellIdioms"
    static let cursorLandingDotEnabled = "cursorLandingDotEnabled"
    static let targetAppLockEnabled = "targetAppLockEnabled"
    static let translateTargetLanguage = "translateTargetLanguage"
    static let markdownVaultEnabled = "markdownVaultEnabled"
    static let markdownVaultPath = "markdownVaultPath"
    static let markdownVaultBookmark = "markdownVaultBookmark"
    static let markdownVaultConfig = "markdownVaultConfig"
    static let sendItPolicy = "sendItPolicy"
    static let momentFlagShortcut = "momentFlagShortcut"
    static let shapeDictationShortcut = "shapeDictationShortcut"
}
