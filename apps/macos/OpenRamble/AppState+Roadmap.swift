import AppKit
import DictationCore
import Foundation
import LocalASR

extension AppState {

    /// The microphone is open, so the Mac's own sound is in its way. A recording
    /// of that sound would get quieter with it, so then it is left alone. So is
    /// the next table on the walk around Ramble, which has to be heard.
    func turnSoundDown() {
        guard microphoneHears, quieterSound, !isRecordingInProgress, !hasNextTable else { return }
        // A paused take can still be transcribing when the next microphone wakes.
        if dictationState == .listening && isRamblePaused { return }
        quieterSoundController.dictationStarted(
            isMusicPaused: mediaPlaybackController.didPauseMediaForCurrentSession
        )
    }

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
            quieterSoundController.dictationEnded(isPause: true)
            (overlay as? any OverlayModePresenting)?.setRamblePaused(true)
            persistActiveRecoveryCheckpoint(at: now)
            return true
        case .resumeRecording:
            guard controller?.setPaused(false) == true else { return false }
            _ = ramblePauseState.resume(at: now)
            isRamblePaused = false
            turnSoundDown()
            (overlay as? any OverlayModePresenting)?.setRamblePaused(false)
            persistActiveRecoveryCheckpoint(at: now)
            return true
        case .passThrough:
            return false
        }
    }

    /// Saves a live checkpoint (e.g. rolling preview update or periodic timer) for crash recovery.
    public func recordRecoveryCheckpoint(partialTranscript: String, at now: Date = Date()) {
        lastLivePreviewText = partialTranscript
        persistActiveRecoveryCheckpoint(at: now)
    }

    func beginRambleSessionTracking(sessionID: UUID = UUID(), at now: Date = Date()) {
        ramblePauseState.start(sessionID: sessionID, at: now)
        isRamblePaused = false
        lastLivePreviewText = nil
        (overlay as? any OverlayModePresenting)?.setRamblePaused(false)
        persistActiveRecoveryCheckpoint(at: now)
        startRecoveryCheckpointTimer()
    }

    func finishRambleSessionTracking(sessionID: UUID? = nil, at now: Date = Date()) {
        if let sessionID, !ramblePauseState.isActive || ramblePauseState.sessionID != sessionID {
            // Another take owns the foreground pause/draft state now; only
            // close the completed session's own draft on disk.
            if let store = crashRecoveryDraftStore {
                try? store.markCleanFinish(id: sessionID)
                reloadPendingRecoveryDrafts()
            }
            return
        }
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

        guard mayWriteHistory, !isRunningTakeDeleted, let store = crashRecoveryDraftStore else { return }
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
            try? store.saveCheckpoint(draft)
            try? store.markCanceledRecoverable(id: activeID, at: now)
        } else {
            try? store.markCleanFinish(id: activeID)
        }
        reloadPendingRecoveryDrafts()
    }

    /// Whether dictated words may be written down now. Drafts hold the same
    /// words as History, so the same two settings speak for both.
    var mayWriteHistory: Bool {
        historyRetention != .never
    }

    private var hasLiveWords: Bool {
        lastLivePreviewText?.contains { !$0.isWhitespace } == true
    }

    func persistActiveRecoveryCheckpoint(at now: Date = Date()) {
        guard mayWriteHistory,
              !isRunningTakeDeleted,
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
        try? store.saveCheckpoint(draft)
    }

    func reloadPendingRecoveryDrafts() {
        guard let store = crashRecoveryDraftStore else {
            pendingRecoveryDrafts = []
            return
        }
        // A draft lives no longer than the take it would have become.
        if historyRetention == .never {
            removeRecoveryDrafts()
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

    /// Restores an interrupted or accidentally canceled ramble draft into History
    /// (and copies it to this Mac's clipboard if text exists).
    public func restoreRecoveryDraft(_ draft: CrashRecoveryDraft) {
        guard let draft = pendingRecoveryDrafts.first(where: { $0.id == draft.id }) else { return }
        let trimmed = draft.partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        var isInHistory = false
        var isCopied = false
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
                isCopied = true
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
                ? L10n.tr("The draft was empty and was removed.")
                : [
                    isInHistory ? L10n.mac("The draft is back in Ramble.") : nil,
                    isCopied ? L10n.tr("Copied to this Mac only.") : nil,
                ].compactMap { $0 }.joined(separator: " ")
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

    // MARK: - #4 Audio Routing Policy

    public var audioRoutingPolicy: AudioRoutingPolicy {
        AudioRoutingPolicy(
            protectBluetoothA2DP: !RetiredSwitch.protectBluetoothA2DP.isOff(in: defaults),
            preferExternalMicOverBuiltIn: true,
            pinnedInputDeviceID: inputDeviceUID
        )
    }

    // MARK: - #6 Zero-Config Git Repo Context (`@file` + Spoken Shell Idioms)

    /// Ordered vocabulary merged via `DynamicVocabularyPriority`:
    /// personal dictionary → active repo context → focused field context.
    public var effectiveRecognitionVocabulary: [String] {
        let userTerms = Self.vocabularyTerms(from: replacements)
        let repoTerms = activeRepoContext?.allBoostTerms ?? []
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
        guard !RetiredSwitch.useRepoContext.isOff(in: defaults),
              RepoContextResolver.isCodingTarget(target),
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
            notify(DictationNotice(kind: .info, message: L10n.tr("There is no recent dictation to continue.")))
            return
        }
        // Armed only together with its own take: left armed, it would swallow
        // the next ordinary one.
        guard dictationState == .idle, isDictationReady else { return }
        continuingHistoryEntryID = target.id
        continuingSessionID = nil
        controller?.begin(
            handsFree: true,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady
        )
        if let session = controller?.currentSessionID {
            continuingSessionID = session
        } else {
            continuingHistoryEntryID = nil
        }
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
        guard let historyStore else { return false }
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
        forgetWhatWasMade(of: entry.id)
        continuingHistoryEntryID = nil
        continuingSessionID = nil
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
        let original = entry.text
        shapeProblem = nil
        guard let recipe else {
            shapedRambles[entry.id] = nil
            return
        }
        shapingEntryID = entry.id
        defer { if shapingEntryID == entry.id { shapingEntryID = nil } }
        let shaped = await RambleShaper.shape(original, recipe: recipe, intelligence: intelligence)
        // Not every recipe works without a language model, and a model may
        // fail. The page then keeps what it showed and says so.
        guard let words = shaped.shaped, words != original else {
            shapeProblem = ShapeProblem(
                entryID: entry.id,
                message: L10n.tr("Couldn’t shape this dictation. Your words are unchanged.")
            )
            return
        }
        // The words may have been corrected while the model worked.
        guard history.first(where: { $0.id == entry.id })?.text ?? original == original else { return }
        shapedRambles[entry.id] = shaped
    }

    // MARK: - Every dictation in one file

    /// The dictations as one Markdown file, or `nil` when none has words.
    public func dictationsAsMarkdown() -> String? {
        let entries = history.filter { !$0.text.isEmpty }.map { entry in
            MarkdownExport.Entry(date: entry.date, text: entry.text, shaped: shapedRambles[entry.id]?.shaped)
        }
        return entries.isEmpty ? nil : MarkdownExport.file(entries)
    }

    // MARK: - #12 Target-App Lock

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

    public func setSendItEnabled(_ enabled: Bool, forBundleIdentifier bundleID: String) {
        var next = sendItPolicy
        next.setEnabled(enabled, forBundleIdentifier: bundleID)
        sendItPolicy = next
    }

    /// The app a take goes to: the one it started in, while Target-App Lock
    /// holds it, and otherwise the one in front.
    public func resolvedDestinationTarget(frontmost: TargetApplication?) -> TargetApplication? {
        if targetAppLockEnabled, let lockedOriginTarget { return lockedOriginTarget }
        return frontmost
    }

    // MARK: - Notes an earlier version kept next to a recording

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

    private func meetingNotesFileURL(for recordingID: UUID) -> URL? {
        guard let store = meetingStore else { return nil }
        let dir = store.isPublished(recordingID)
            ? store.directory(for: recordingID)
            : store.incompleteDirectory(for: recordingID)
        return dir.appending(path: "notes.json", directoryHint: .notDirectory)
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
        shapeProblem = nil
        do {
            let translated = try await offlineTranslator.translate(sourceText, targetLanguageCode: language)
            translations[entry.id] = Translation(text: translated, language: language)
        } catch {
            shapeProblem = ShapeProblem(entryID: entry.id, message: error.localizedDescription)
        }
    }

    public func recordTranslatedText(_ translated: String, in language: String, for entryID: UUID) {
        translations[entryID] = Translation(text: translated, language: language)
        shapeProblem = nil
    }

    // MARK: - Your numbers

    /// Counts one dictation: how many words, how long. Never which.
    func countDictation(text: String, audioSeconds: TimeInterval) {
        guard let store = rambleStatsStore else { return }
        let take = RambleTakeMetrics(wordCount: RambleTakeMetrics.countWords(in: text), audioSeconds: audioSeconds)
        guard take.wordCount > 0, let updated = try? store.record(take) else { return }
        rambleStats = updated
        devices?.touched()
    }

    // MARK: - #21 Moment flags in recordings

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
                message: L10n.tr("Moment marked at %@.", flag.formattedTimestamp)
            ))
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

    /// The flags of deleted takes and recordings go with them.
    func forgetMomentFlags(of ids: [UUID]) {
        let before = momentFlagsByItemID.count
        for id in ids { momentFlagsByItemID[id] = nil }
        if momentFlagsByItemID.count != before { persistMomentFlags() }
    }

    func persistMomentFlags() {
        guard let url = momentFlagsFileURL else { return }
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

    // MARK: - Search in History

    /// The dictations and recordings that hold these words, then those that
    /// come close, or `nil` when the search was cancelled for a newer one.
    func searchHistory(_ query: String) async -> RecallResults? {
        await rambleRecall.find(query, in: RambleRecall.Library(
            history: history,
            recordings: recordings,
            transcripts: loadedTranscripts,
            meetingStore: meetingStore
        ))
    }

    /// The search is over: the words read for it leave memory.
    func forgetHistorySearch() {
        Task { [rambleRecall] in await rambleRecall.forget() }
    }

    // MARK: - #40 Hardware Triggers

    func handleHardwareTriggerCommand(_ command: HardwareTriggerCommand) {
        switch command {
        case .ignore:
            break
        case let .start(handsFree):
            guard dictationState == .idle, !isRecoveryOperationActive, explainIfNotReady() else { return }
            controller?.begin(
                handsFree: handsFree,
                isEnabled: isDictationReady,
                isModelReady: modelState.isReady
            )
        case .stop:
            stopCurrentRecording()
        }
    }

    /// Test helper reloading persisted history entries from disk into memory.
    func reloadHistoryForTests() {
        guard let historyStore else { return }
        history = historyStore.load()
    }
}

/// Switches that were in Settings up to 0.65. What they switched is now always
/// on, except for a person who had turned it off: nobody asked them.
enum RetiredSwitch: String {
    case protectBluetoothA2DP, useRepoContext, formatSpokenShellIdioms

    func isOff(in defaults: UserDefaults) -> Bool { defaults.object(forKey: rawValue) as? Bool == false }
}

/// Up to 0.65 every app could have a style of its own. Ramble now goes by the
/// kind of app, except where a person had asked for no changes at all.
enum RetiredStyles {
    static func isLiteral(_ target: TargetApplication?, in defaults: UserDefaults) -> Bool {
        let literal = ToneProfile.literal.rawValue
        guard let id = target?.bundleIdentifier?.lowercased() else { return false }
        if let chosen = (defaults.dictionary(forKey: "appToneOverrides") as? [String: String])?
            .first(where: { $0.key.lowercased() == id })?.value {
            return chosen == literal
        }
        // The style for apps Ramble does not know.
        return ToneProfile.defaultProfile(for: PromptModePolicy.category(for: target)) == nil
            && defaults.string(forKey: "defaultToneProfile") == literal
    }
}

extension SendItTargetPolicy {
    /// A new installation uses the ordinary defaults. A damaged preference
    /// cannot establish permission for a key in another app.
    static func saved(in defaults: UserDefaults) -> SendItTargetPolicy {
        guard let raw = defaults.object(forKey: RoadmapKeys.sendItPolicy) else { return SendItTargetPolicy() }
        guard let data = raw as? Data, let policy = try? JSONDecoder().decode(Self.self, from: data) else {
            return SendItTargetPolicy(allowAllTerminals: false)
        }
        return policy
    }
}

enum RoadmapKeys {
    static let quieterSound = "quieterSound"
    static let checksWordsTwice = "checksWordsTwice"
    static let autoPauseMedia = "autoPauseMedia"
    static let targetAppLockEnabled = "targetAppLockEnabled"
    static let translateTargetLanguage = "translateTargetLanguage"
    static let sendItPolicy = "sendItPolicy"
    static let momentFlagShortcut = "momentFlagShortcut"
}
