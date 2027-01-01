import DictationCore
import Foundation

/// Everything the Mac app may keep on the disk: what it is, which button deletes
/// it, who can read it, and whether a backup takes it along. A file or a key that
/// isn't here fails the tests, so nothing new appears without a decision.
/// The app's own tests read this file too.
public enum StorageInventory {
    public enum BackupRule: String, Sendable, Equatable {
        /// Must be excluded from Time Machine backups (`isExcludedFromBackup == true`).
        case excluded
        /// Intentionally included in backups (e.g. dictations, recordings, standard preferences).
        case included
    }

    public enum DeletionControl: String, Sendable, Equatable, Hashable {
        case forgetMyVoice = "Delete my voice"
        case forgetLips = "Delete (lips)"
        case deleteAll = "Delete all"
        case deletePersonalModel = "Delete what it learned…"
        case removeExtraModels = "Remove Extra downloads"
        case removeModel = "Remove model"
        case forgetKnownVoice = "Delete the voice of <name> (People I named in recordings)"
        case problemLogOff = "Keep notes about problems off"
        case removeDevice = "Remove <device>"
        case deleteRecording = "Delete recording"
        case dictionaryUI = "Dictionary"
        case snippetsUI = "Snippets"
        case automatic = "Automatic cleanup"
        case manualOrAppRemoval = "Manual / removing app data"
        case preferences = "App preferences"
    }

    public enum PathMatch: Sendable, Equatable {
        case exact(String)
        case prefix(String)
        case regex(String)

        public func matches(_ relativePath: String) -> Bool {
            switch self {
            case let .exact(expected):
                return relativePath == expected
            case let .prefix(prefix):
                return relativePath.hasPrefix(prefix)
            case let .regex(pattern):
                return relativePath.range(of: pattern, options: .regularExpression) != nil
            }
        }
    }

    public struct FileEntry: Sendable, Equatable {
        public let name: String
        public let match: PathMatch
        public let what: String
        public let deletedBy: [DeletionControl]
        /// Expected POSIX permission bits (`0o600`, `0o700`), or `nil` for standard/user-managed modes.
        public let mode: Int?
        public let backup: BackupRule
        /// When `true` and `backup == .excluded`, the item itself (not only an
        /// ancestor directory) must carry `isExcludedFromBackup = true`.
        public let directBackupExclusion: Bool

        public init(
            name: String,
            match: PathMatch,
            what: String,
            deletedBy: [DeletionControl],
            mode: Int?,
            backup: BackupRule,
            directBackupExclusion: Bool = true
        ) {
            self.name = name
            self.match = match
            self.what = what
            self.deletedBy = deletedBy
            self.mode = mode
            self.backup = backup
            self.directBackupExclusion = directBackupExclusion
        }
    }

    public struct DefaultsEntry: Sendable, Equatable {
        public let name: String
        public let match: PathMatch
        public let what: String
        public let deletedBy: [DeletionControl]
        public let backup: BackupRule

        public init(
            name: String,
            match: PathMatch,
            what: String,
            deletedBy: [DeletionControl],
            backup: BackupRule = .included
        ) {
            self.name = name
            self.match = match
            self.what = what
            self.deletedBy = deletedBy
            self.backup = backup
        }
    }

    public struct Catalog: Sendable, Equatable {
        public let files: [FileEntry]
        public let defaultsKeys: [DefaultsEntry]

        public init(files: [FileEntry], defaultsKeys: [DefaultsEntry]) {
            self.files = files
            self.defaultsKeys = defaultsKeys
        }
    }

    /// The canonical inventory table for OpenRamble on macOS.
    ///
    /// Note: legacy keys `usualVoices`, `lastVoiceLesson`, and `voiceOfferState`
    /// are intentionally ABSENT from `defaultsKeys` because they live in `0600`
    /// backup-excluded files instead of `UserDefaults`.
    public static let macCatalog = Catalog(
        files: [
            // Voice & personal adaptation stores (0600/0700, excluded from backups)
            FileEntry(
                name: "voice-lock-profile.json",
                match: .exact("voice-lock-profile.json"),
                what: "Voice Lock spoken/whispered embeddings and lesson loudness per microphone",
                deletedBy: [.forgetMyVoice],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "voice-cleaner-owner.json",
                match: .exact("voice-cleaner-owner.json"),
                what: "Target-speaker cleaner owner vector (192 floats)",
                deletedBy: [.forgetMyVoice, .removeExtraModels],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "usual-voices.json",
                match: .exact(UsualVoiceStore.fileName),
                what: "Recent voice likeness scores per microphone",
                deletedBy: [.forgetMyVoice],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "voice-offer-state.json",
                match: .exact(VoiceOfferStateStore.fileName),
                what: "Post-dictation voice, whisper, and model offer counts and dates",
                deletedBy: [.forgetMyVoice, .deleteAll],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "three-mic-direction.orr1",
                match: .exact(ThreeMicSettings.directionPriorFileName),
                what: "Built-in three-microphone quiet-learned owner direction relative transfer function prior (~51 KB POD, no audio or voiceprint)",
                deletedBy: [.forgetMyVoice, .deleteAll],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "whisper-owner-place.orr1",
                match: .exact(ThreeMicSettings.whisperOwnerPlaceFileName),
                what: "Built-in three-microphone quiet-learned owner mouth place (64 KB POD, no audio or voiceprint)",
                deletedBy: [.forgetMyVoice, .deleteAll],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "last-voice-lesson.json",
                match: .exact("last-voice-lesson.json"),
                what: "Counts and dates from the last lesson of Learn from my dictations",
                deletedBy: [.forgetMyVoice, .deletePersonalModel],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "pending-deletions.json",
                match: .exact(PendingDeletionStore.fileName),
                what: "Write-ahead queue of unfinished deletions retried on next launch",
                deletedBy: [.automatic],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "voiceprints.json",
                match: .exact("voiceprints.json"),
                what: "Named local speaker voiceprints for recordings",
                deletedBy: [.forgetKnownVoice],
                mode: 0o600,
                backup: .excluded
            ),

            // Lip learning sums, personal mouth models, .e1 caches, and camera offsets
            FileEntry(
                name: "LipSums",
                match: .exact("LipSums"),
                what: "Private directory for lip learning sums, personal mouth models, and camera offsets",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "LipSums/*",
                match: .regex(#"^LipSums/(?:cam-[0-9a-f]{16}-normal\.(?:ormsum|eyes|eyes\.e1)|own-[0-9a-f]{12}\.(?:eyes|eyes\.e1)|camera_offsets\.orso)$"#),
                what: "Lip adaptation sums, personal mouth model, compiled .e1 cache, or camera-mic clock offsets",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o600,
                backup: .excluded
            ),

            // A lesson of the lips: the lines while they are read, and what was learned
            FileEntry(
                name: "Models/PersonalLips",
                match: .exact("Models/PersonalLips"),
                what: "Private directory for what Ramble learned about the person's lips",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/PersonalLips/(reading|unfinished)",
                match: .regex(#"^Models/PersonalLips/(?:reading|unfinished)$"#),
                what: "Private folder for the lines of a lesson that is running, or for what its helper hasn't finished",
                deletedBy: [.forgetLips, .deleteAll, .automatic],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/PersonalLips/(reading/*.eyes|unfinished/lips.gguf)",
                match: .regex(#"^Models/PersonalLips/(?:reading/[0-9]+\.eyes|unfinished/lips\.gguf)$"#),
                what: "The lip reader's numbers for one line that was read, or a part that isn't finished",
                deletedBy: [.forgetLips, .deleteAll, .automatic],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/PersonalLips/lips.json",
                match: .exact("Models/PersonalLips/lips.json"),
                what: "Pointer naming the part in use, its hash and size",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/PersonalLips/<12hex>",
                match: .regex(#"^Models/PersonalLips/[0-9a-f]{12}$"#),
                what: "Versioned private folder for one learned part",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/PersonalLips/<12hex>/lips.gguf",
                match: .regex(#"^Models/PersonalLips/[0-9a-f]{12}/lips\.gguf$"#),
                what: "What the lip reader learned about the person's lips",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o600,
                backup: .excluded
            ),

            // What dictations gave for a lesson of the lips
            FileEntry(
                name: "Models/PersonalLips/dictations",
                match: .exact("Models/PersonalLips/dictations"),
                what: "Private folder for the dictations that teach the lips",
                deletedBy: [.forgetLips, .deleteAll],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/PersonalLips/dictations/<UUID>.eyes",
                match: .regex(#"^Models/PersonalLips/dictations/[0-9A-F-]{36}\.eyes$"#),
                what: "The lip reader's numbers for one dictation, the newest 15 minutes, gone with the dictation",
                deletedBy: [.forgetLips, .deleteAll, .automatic],
                mode: 0o600,
                backup: .excluded
            ),

            // Dictation history (intentionally backed up like documents)
            FileEntry(
                name: "History",
                match: .exact("History"),
                what: "Dictation history directory",
                deletedBy: [.deleteAll],
                mode: nil,
                backup: .included
            ),
            FileEntry(
                name: "History/*",
                match: .prefix("History/"),
                what: "Dictation history index, audio clips (.wav/.flac), word times, damaged backups, and Undo trash",
                deletedBy: [.deleteAll],
                mode: nil,
                backup: .included
            ),
            FileEntry(
                name: "crash-recovery-drafts.json",
                match: .exact("crash-recovery-drafts.json"),
                what: "Crash recovery checkpoints for in-progress or canceled dictations",
                deletedBy: [.deleteAll],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "moment-flags.json",
                match: .exact("moment-flags.json"),
                what: "User-flagged moments beside dictations and recordings",
                deletedBy: [.deleteAll, .deleteRecording],
                mode: nil,
                backup: .included
            ),

            // Transient audio, speaker ducking, and CLI rendezvous lock
            FileEntry(
                name: "Takes",
                match: .exact("Takes"),
                what: "Transient directory for active dictation audio",
                deletedBy: [.automatic, .deleteAll],
                mode: nil,
                backup: .excluded
            ),
            FileEntry(
                name: "Takes/*",
                match: .prefix("Takes/"),
                what: "In-flight dictation audio deleted when recognition ends",
                deletedBy: [.automatic, .deleteAll],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
            FileEntry(
                name: "RecoveredAudio",
                match: .exact("RecoveredAudio"),
                what: "Audio saved after an error or interrupted session",
                deletedBy: [.deleteAll, .automatic],
                mode: nil,
                backup: .excluded
            ),
            FileEntry(
                name: "RecoveredAudio/*",
                match: .prefix("RecoveredAudio/"),
                what: "Recovered take audio (kept up to 7 days or until deleted)",
                deletedBy: [.deleteAll, .automatic],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
            FileEntry(
                name: "volume.json",
                match: .exact("volume.json"),
                what: "Transient speaker output UID and volume while ducked during dictation",
                deletedBy: [.automatic],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "dictation-priority.lock",
                match: .exact("dictation-priority.lock"),
                what: "0-byte POSIX lock pausing openramble CLI during live dictation",
                deletedBy: [.manualOrAppRemoval],
                mode: 0o600,
                backup: .excluded
            ),

            // Recordings (intentionally backed up like documents)
            FileEntry(
                name: "Recordings",
                match: .exact("Recordings"),
                what: "Meetings, screen recordings, and imported files",
                deletedBy: [.deleteRecording],
                mode: nil,
                backup: .included
            ),
            FileEntry(
                name: "Recordings/*",
                match: .prefix("Recordings/"),
                what: "Recording audio, video, transcript, peaks, metadata, and screen frames",
                deletedBy: [.deleteRecording],
                mode: nil,
                backup: .included
            ),

            // What an AI app asks, and the answer: each there for a moment, until the other side has it
            FileEntry(
                name: "Questions",
                match: .exact("Questions"),
                what: "Private folder in which the command line and the app hand over a question and its answer",
                deletedBy: [.automatic],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Questions/<id>.(question|reply).json",
                match: .regex(#"^Questions/[0-9A-F-]{36}\.(?:question|reply)\.json(?:\.taken|\.received)?$"#),
                what: "A question of an AI app, or the spoken answer to it",
                deletedBy: [.automatic],
                mode: 0o600,
                backup: .excluded
            ),

            // Technical support logs, local stats, and paired local-network devices
            FileEntry(
                name: "SupportLogs",
                match: .exact("SupportLogs"),
                what: "Private directory for local technical event journal",
                deletedBy: [.problemLogOff, .automatic],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "SupportLogs/events-YYYY-MM-DD.jsonl",
                match: .regex(#"^SupportLogs/events-\d{4}-\d{2}-\d{2}\.jsonl$"#),
                what: "Allowlisted technical timings and error codes (max 7 days / 5 MB)",
                deletedBy: [.problemLogOff, .automatic],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "ramble-stats.json",
                match: .exact("ramble-stats.json"),
                what: "Local numeric dictation counts and calendar dates",
                deletedBy: [.manualOrAppRemoval],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "whispers-and-lips.json",
                match: .exact("whispers-and-lips.json"),
                what: "Counts of whispers and of words the lips changed, by calendar day; no words, sound or pictures",
                deletedBy: [.manualOrAppRemoval],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "devices.json",
                match: .exact("devices.json"),
                what: "Local-network device sync keys and paired device list",
                deletedBy: [.removeDevice],
                mode: 0o600,
                backup: .excluded
            ),

            // Models root, personal adapted model, manual model folders, and managed models
            FileEntry(
                name: "Models",
                match: .exact("Models"),
                what: "Root directory for downloaded, manual, and personal models",
                deletedBy: [.removeModel, .removeExtraModels, .deletePersonalModel],
                mode: nil,
                backup: .included
            ),
            FileEntry(
                name: "Models/Personal",
                match: .exact("Models/Personal"),
                what: "Private directory for personal adapted speech model",
                deletedBy: [.deletePersonalModel],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Personal/unfinished",
                match: .exact("Models/Personal/unfinished"),
                what: "Private staging folder while a voice lesson writes a candidate model",
                deletedBy: [.deletePersonalModel, .automatic],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Personal/unfinished/voice.gguf",
                match: .exact("Models/Personal/unfinished/voice.gguf"),
                what: "In-progress adapted speech model candidate",
                deletedBy: [.deletePersonalModel, .automatic],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Personal/voice.json",
                match: .exact("Models/Personal/voice.json"),
                what: "Pointer naming the active adapted speech model hash and size",
                deletedBy: [.deletePersonalModel],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Personal/<12hex>",
                match: .regex(#"^Models/Personal/[0-9a-f]{12}$"#),
                what: "Versioned private folder for one adapted speech model",
                deletedBy: [.deletePersonalModel],
                mode: 0o700,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Personal/<12hex>/(voice.gguf|.checked.json)",
                match: .regex(#"^Models/Personal/[0-9a-f]{12}/(?:voice\.gguf|\.checked\.json)$"#),
                what: "Personal adapted speech model weights or verification stamp",
                deletedBy: [.deletePersonalModel],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/SecondEar",
                match: .exact("Models/SecondEar"),
                what: "Manual add-on folder for second-ear models",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/SecondEar/*",
                match: .prefix("Models/SecondEar/"),
                what: "Manually placed second-ear model files",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
            FileEntry(
                name: "Models/VoiceCleaner",
                match: .exact("Models/VoiceCleaner"),
                what: "Manual add-on folder for target-speaker cleaner weights",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/VoiceCleaner/*",
                match: .prefix("Models/VoiceCleaner/"),
                what: "Manually placed cleaner model weights",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
            FileEntry(
                name: "Models/Eyes",
                match: .exact("Models/Eyes"),
                what: "Manual add-on folder for lip reading weights",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Eyes/*.e1",
                match: .regex(#"^Models/Eyes/.*\.e1$"#),
                what: "Compiled mouth-model weight cache beside manual mouth.eyes",
                deletedBy: [.manualOrAppRemoval],
                mode: 0o600,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/Eyes/*",
                match: .prefix("Models/Eyes/"),
                what: "Manually placed lip reading model files",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
            FileEntry(
                name: "Models/LipReader",
                match: .exact("Models/LipReader"),
                what: "Folder of the lip reader that has words of its own",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded
            ),
            FileEntry(
                name: "Models/LipReader/*",
                match: .prefix("Models/LipReader/"),
                what: "The lip reader's file",
                deletedBy: [.manualOrAppRemoval],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
            FileEntry(
                name: "Models/<managed-model>/*",
                match: .regex(#"^Models/(?!Personal(?:Lips)?(?:/|$)|SecondEar(?:/|$)|VoiceCleaner(?:/|$)|Eyes(?:/|$)|LipReader(?:/|$))[^/]+(?:/.*)?$"#),
                what: "Downloaded speech, speaker, Hebrew, teacher, or Extra model files",
                deletedBy: [.removeModel, .removeExtraModels, .deletePersonalModel],
                mode: nil,
                backup: .excluded,
                directBackupExclusion: false
            ),
        ],
        defaultsKeys: [
            // Game position (cleared by Delete all)
            DefaultsEntry(
                name: "voiceGameNextStory",
                match: .exact("voiceGameNextStory"),
                what: "Next story index for the Reed aloud game",
                deletedBy: [.deleteAll]
            ),
            // User dictionary, snippets, and writing habits
            DefaultsEntry(
                name: "replacements",
                match: .exact("replacements"),
                what: "Personal pronunciation dictionary entries",
                deletedBy: [.dictionaryUI]
            ),
            DefaultsEntry(
                name: "replacements.unreadable.*",
                match: .prefix("replacements.unreadable."),
                what: "Quarantined copy of an unreadable dictionary",
                deletedBy: [.preferences]
            ),
            DefaultsEntry(
                name: "voiceSnippets",
                match: .exact("voiceSnippets"),
                what: "User-defined voice snippets",
                deletedBy: [.snippetsUI]
            ),
            DefaultsEntry(
                name: "voiceSnippets.unreadable.*",
                match: .prefix("voiceSnippets.unreadable."),
                what: "Quarantined copy of unreadable voice snippets",
                deletedBy: [.preferences]
            ),
            DefaultsEntry(
                name: "writingHabits",
                match: .exact("writingHabits"),
                what: "Four counts of ё/е and Вы/вы spelling preference",
                deletedBy: [.preferences]
            ),
            // Standard user preferences & shortcuts
            DefaultsEntry(name: "hotkey", match: .exact("hotkey"), what: "Dictation hold key", deletedBy: [.preferences]),
            DefaultsEntry(name: "soundsEnabled", match: .exact("soundsEnabled"), what: "Dictation feedback sounds switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "copyShortcut", match: .exact("copyShortcut"), what: "Paste last dictation shortcut", deletedBy: [.preferences]),
            DefaultsEntry(name: "recordingShortcut", match: .exact("recordingShortcut"), what: "Meeting recording shortcut", deletedBy: [.preferences]),
            DefaultsEntry(name: "screenRecordingShortcut", match: .exact("screenRecordingShortcut"), what: "Screen recording shortcut", deletedBy: [.preferences]),
            DefaultsEntry(name: "editSelectionShortcut", match: .exact("editSelectionShortcut"), what: "Edit selection shortcut", deletedBy: [.preferences]),
            DefaultsEntry(name: "appendsTrailingSpace", match: .exact("appendsTrailingSpace"), what: "Trailing space switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "inputDeviceUID", match: .exact("inputDeviceUID"), what: "Preferred microphone choice", deletedBy: [.preferences]),
            DefaultsEntry(name: "presence", match: .exact("presence"), what: "Menu bar and Dock presence", deletedBy: [.preferences]),
            DefaultsEntry(name: "detailedLogging", match: .exact("detailedLogging"), what: "Keep a problem log switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "stopsOnSilence", match: .exact("stopsOnSilence"), what: "Stop hands-free dictation on silence switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "overlayPlacement", match: .exact("overlayPlacement"), what: "Listening window placement", deletedBy: [.preferences]),
            DefaultsEntry(name: "overlaySize", match: .exact("overlaySize"), what: "Listening window size", deletedBy: [.preferences]),
            DefaultsEntry(name: "shownFinishKey", match: .exact("shownFinishKey"), what: "The dictation key whose finishing hint was shown", deletedBy: [.preferences]),
            DefaultsEntry(name: "showsLivePreview", match: .exact("showsLivePreview"), what: "Show words while talking switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "coverHistoryText", match: .exact("coverHistoryText"), what: "Cover history text switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "historyRetention", match: .exact("historyRetention"), what: "Keep my dictations retention policy", deletedBy: [.preferences]),
            DefaultsEntry(name: "historyLimit", match: .exact("historyLimit"), what: "Legacy dictation count limit", deletedBy: [.preferences]),
            DefaultsEntry(name: "detectCalls", match: .exact("detectCalls"), what: "Offer to record calls switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "spotlightIndexingEnabled", match: .exact("spotlightIndexingEnabled"), what: "Local Spotlight indexing switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "voiceLockEnabled", match: .exact("voiceLockEnabled"), what: "Only my voice switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "usesPersonalModel", match: .exact("usesPersonalModel"), what: "Use what Ramble learned switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "seenVoiceUpgradeModelID", match: .exact("seenVoiceUpgradeModelID"), what: "Last dismissed model upgrade notice ID", deletedBy: [.preferences]),
            DefaultsEntry(name: "quieterSound", match: .exact("quieterSound"), what: "Turn sound down while I talk switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "checksWordsTwice", match: .exact("checksWordsTwice"), what: "Second-ear word check switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "modelsOnTheirWay", match: .exact("modelsOnTheirWay"), what: "Languages whose better model was switched on and hasn't arrived", deletedBy: [.preferences]),
            DefaultsEntry(name: "triesNewThingsEarly", match: .exact("triesNewThingsEarly"), what: "Try new things early switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "experimentChoices", match: .exact("experimentChoices"), what: "Which experiments are on or off", deletedBy: [.preferences]),
            DefaultsEntry(name: "autoPauseMedia", match: .exact("autoPauseMedia"), what: "Auto-pause media switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "targetAppLockEnabled", match: .exact("targetAppLockEnabled"), what: "A switch of 0.75 and before, not read any more", deletedBy: [.preferences]),
            DefaultsEntry(name: "translateTargetLanguage", match: .exact("translateTargetLanguage"), what: "Translation target language", deletedBy: [.preferences]),
            DefaultsEntry(name: "sendItPolicy", match: .exact("sendItPolicy"), what: "Apps allowed for Send it command", deletedBy: [.preferences]),
            DefaultsEntry(name: "whisperNotePolicy", match: .exact("whisperNotePolicy"), what: "AI apps that are told which words were whispered", deletedBy: [.preferences]),
            DefaultsEntry(name: "momentFlagShortcut", match: .exact("momentFlagShortcut"), what: "Flag moment shortcut", deletedBy: [.preferences]),
            DefaultsEntry(name: "lipReadingEnabled", match: .exact("lipReadingEnabled"), what: "Read my lips switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "lipsWereAskedFor", match: .exact("lipsWereAskedFor"), what: "Whether that switch was turned on by a click, yes or no", deletedBy: [.preferences]),
            DefaultsEntry(name: "knowsYourMouth", match: .exact("knowsYourMouth"), what: "Whether the mouth in front of the camera proved to be the person's, yes or no", deletedBy: [.forgetLips, .deleteAll, .forgetMyVoice]),
            DefaultsEntry(name: "passedOverWhisperReading", match: .exact("passedOverWhisperReading"), what: "Whether the whispered lines were left, yes or no", deletedBy: [.preferences]),
            DefaultsEntry(name: "lipsLearnFromDictations", match: .exact("lipsLearnFromDictations"), what: "Whether Ramble may learn the person's lips, yes or no", deletedBy: [.forgetLips, .deleteAll]),
            DefaultsEntry(name: "lastLipLesson", match: .exact("lastLipLesson"), what: "When the last lesson of the lips ended, and how many minutes it was short of", deletedBy: [.forgetLips, .deleteAll]),
            DefaultsEntry(name: "teachesLips", match: .exact("teachesLips"), what: "Hidden switch that shows Let Ramble learn my lips", deletedBy: [.preferences]),
            DefaultsEntry(name: "lipLessons", match: .exact("lipLessons"), what: "How many lessons of the lips were kept, a number", deletedBy: [.preferences]),
            DefaultsEntry(name: "whispersLately", match: .exact("whispersLately"), what: "A yes or no of 0.77 and before about whispers, not read any more", deletedBy: [.preferences]),
            DefaultsEntry(name: "learnsYourLipsEnabled", match: .exact("learnsYourLipsEnabled"), what: "Learn my lips switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "markAnchoredVoiceLockEnabled", match: .exact("markAnchoredVoiceLockEnabled"), what: "Hidden mark-anchored Voice Lock switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "lipReadingModelPath", match: .exact("lipReadingModelPath"), what: "Developer lip model path override", deletedBy: [.preferences]),
            DefaultsEntry(name: "eyesModelPath", match: .exact("eyesModelPath"), what: "Developer eyes model path override", deletedBy: [.preferences]),
            DefaultsEntry(name: "lipLearningFormPath", match: .exact("lipLearningFormPath"), what: "Developer lip learning form path override", deletedBy: [.preferences]),
            DefaultsEntry(name: "learnFromEdits", match: .exact("learnFromEdits"), what: "Learn words fixed by hand switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "useFieldContext", match: .exact("useFieldContext"), what: "Read focused field context switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "streamLongTakes", match: .exact("streamLongTakes"), what: "Hidden long-take streaming switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "screenRecordingOptions", match: .exact("screenRecordingOptions"), what: "Screen recording display/camera preferences", deletedBy: [.preferences]),
            DefaultsEntry(name: "systemAudioDeclined", match: .exact("systemAudioDeclined"), what: "System audio recording declined state", deletedBy: [.preferences]),
            DefaultsEntry(name: "systemAudioIntroShown", match: .exact("systemAudioIntroShown"), what: "System audio intro shown flag", deletedBy: [.preferences]),
            DefaultsEntry(name: "systemAudioLastResult", match: .exact("systemAudioLastResult"), what: "System audio last permission check result", deletedBy: [.preferences]),
            DefaultsEntry(name: "onboardingCompleted", match: .exact("onboardingCompleted"), what: "Onboarding completed flag", deletedBy: [.preferences]),
            DefaultsEntry(name: "historyWasDamaged", match: .exact("historyWasDamaged"), what: "Whether the list of dictations was found damaged and nobody has read that yet, yes or no", deletedBy: [.deleteAll]),
            DefaultsEntry(name: "onboardingSavedStep", match: .exact("onboardingSavedStep"), what: "In-progress onboarding step", deletedBy: [.preferences]),
            DefaultsEntry(name: "lastSeenReleaseMilestone", match: .exact("lastSeenReleaseMilestone"), what: "Last release milestone shown in What's New", deletedBy: [.preferences]),
            DefaultsEntry(name: "hardwareTriggerBindings", match: .exact("hardwareTriggerBindings"), what: "External trigger device bindings", deletedBy: [.preferences]),
            DefaultsEntry(name: "cleansOtherVoices", match: .exact("cleansOtherVoices"), what: "Hidden voice cleaner switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "otherVoiceWaits", match: .exact("otherVoiceWaits"), what: "Hidden hold other-voice takes switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "secondEarHearsLongTakes", match: .exact("secondEarHearsLongTakes"), what: "Hidden long-take second-ear switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "secondEarAsksTheVoice", match: .exact("secondEarAsksTheVoice"), what: "Hidden second-ear voice check languages", deletedBy: [.preferences]),
            DefaultsEntry(name: "secondEarWritesEnglish", match: .exact("secondEarWritesEnglish"), what: "Hidden English second-ear writer switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "englishCafeAddonMode", match: .exact("englishCafeAddonMode"), what: "Hidden English café add-on activation mode", deletedBy: [.preferences]),
            DefaultsEntry(name: "threeMicrophonesEnabled", match: .exact("threeMicrophonesEnabled"), what: "Hidden three-microphone joining switch", deletedBy: [.preferences]),
            DefaultsEntry(name: "threeMicrophonesOfflineJoin", match: .exact("threeMicrophonesOfflineJoin"), what: "Hidden three-microphone comparison mode", deletedBy: [.preferences]),
            DefaultsEntry(name: "appToneOverrides", match: .exact("appToneOverrides"), what: "Per-app tone overrides", deletedBy: [.preferences]),
            DefaultsEntry(name: "defaultToneProfile", match: .exact("defaultToneProfile"), what: "Default tone profile", deletedBy: [.preferences]),
            DefaultsEntry(name: "interfaceLanguage", match: .exact("interfaceLanguage"), what: "Chosen app interface language", deletedBy: [.preferences]),
            DefaultsEntry(name: "AppleLanguages", match: .exact("AppleLanguages"), what: "macOS language override matching interfaceLanguage", deletedBy: [.preferences]),
            DefaultsEntry(name: "rambleAppearance", match: .exact("rambleAppearance"), what: "Light/Dark/System appearance preference", deletedBy: [.preferences]),
        ]
    )

    /// Walks every file/directory under `supportDirectory` and every key in
    /// `defaults`'s persistent domain for `suiteName`, returning human-readable
    /// violations for any unlisted item, wrong POSIX mode, or missing backup
    /// exclusion.
    public static func audit(
        supportDirectory: URL,
        defaults: UserDefaults,
        suiteName: String,
        catalog: Catalog = macCatalog,
        checkBackupExclusion: Bool = true
    ) throws -> [String] {
        var violations: [String] = []
        let fm = FileManager.default
        let basePath = supportDirectory.standardizedFileURL.path

        if fm.fileExists(atPath: basePath),
           let enumerator = fm.enumerator(
               at: supportDirectory.standardizedFileURL,
               includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
               options: []
           ) {
            for case let item as URL in enumerator {
                let itemPath = item.standardizedFileURL.path
                guard itemPath.hasPrefix(basePath + "/") else { continue }
                let relative = String(itemPath.dropFirst(basePath.count + 1))
                if item.lastPathComponent == ".DS_Store" { continue }

                guard let entry = catalog.files.first(where: { $0.match.matches(relative) }) else {
                    violations.append("Unlisted support item: \(relative)")
                    continue
                }

                if let expectedMode = entry.mode {
                    let attrs = try fm.attributesOfItem(atPath: itemPath)
                    let actualMode = ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
                    if actualMode != expectedMode {
                        let expectedOctal = String(format: "%04o", expectedMode)
                        let actualOctal = String(format: "%04o", actualMode)
                        violations.append("Mode mismatch for \(relative): expected \(expectedOctal), got \(actualOctal)")
                    }
                }

                if checkBackupExclusion && entry.backup == .excluded {
                    let excluded: Bool
                    if entry.directBackupExclusion {
                        excluded = isExcludedFromBackup(item)
                    } else {
                        excluded = isExcludedDirectlyOrByAncestor(item, stoppingAt: supportDirectory.standardizedFileURL)
                    }
                    if !excluded {
                        violations.append("Backup exclusion missing for \(relative)")
                    }
                }
            }
        }

        if let domain = defaults.persistentDomain(forName: suiteName) {
            for key in domain.keys.sorted() {
                if catalog.defaultsKeys.first(where: { $0.match.matches(key) }) == nil {
                    violations.append("Unlisted UserDefaults key: \(key)")
                }
            }
        }

        return violations
    }

    private static func isExcludedFromBackup(_ url: URL) -> Bool {
        var target = url
        target.removeAllCachedResourceValues()
        return (try? target.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
    }

    private static func isExcludedDirectlyOrByAncestor(_ url: URL, stoppingAt root: URL) -> Bool {
        var current = url.standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        while current.path.hasPrefix(rootPath) && current.path != rootPath {
            if isExcludedFromBackup(current) { return true }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return false
    }
}
