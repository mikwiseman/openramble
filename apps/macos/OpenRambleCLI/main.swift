import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import DictationCore
import Foundation
import ImageIO
import LocalASR
import UniformTypeIdentifiers

func diagnostic(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

let usage = """
Usage: openramble AUDIO_FILE [--format txt|json|srt|vtt]
       openramble AUDIO_FILE... --output-dir DIRECTORY [--format FORMAT]
       openramble last [--json]
       openramble search <query> [--limit N] [--json]
       openramble history search <query> [--limit N] [--json]
       openramble listen [--timeout SEC] [--json]
       openramble meetings list [--json] [--limit N] [--completed-only]
       openramble meetings get <id|latest> [--format markdown|json|txt]
       openramble meetings path <id|latest>
       openramble dictionary list [--json]
       openramble dictionary add <written> [--spoken <phrase>] [--no-inflect] [--no-phonetic] [--no-boost]
       openramble dictionary snippet <trigger> <expansion>
       openramble dictionary remove <spoken>
       openramble dictionary remove-snippet <trigger>
       openramble dictionary import <file.json | -> [--json]
       openramble dictionary export [file.json]
       openramble dictionary link [--qr] [--qr-png PATH]
       openramble --check-model

Uses the installed OpenRamble Voice model offline, even when the GUI is closed.
With --hebrew it uses the optional Hebrew model from Settings → Setup.
The `last`, `history`, `listen`, `meetings`, and `dictionary` subcommands operate on local OpenRamble data offline.
Results go to stdout or separate files in --output-dir; progress goes to stderr.
Existing output files are never overwritten. One failed input does not stop others.
Long jobs yield while OpenRamble is dictating. Ctrl-C stops the job safely.

Options:
  --format FORMAT        txt (default), json, srt or vtt (markdown/json/txt for meetings get)
  --output-dir DIRECTORY write separate transcripts here
  --diarize              identify speakers offline (included with OpenRamble Voice in Settings → Setup)
  --hebrew               the audio is in Hebrew: use the Hebrew model
  --model-dir DIRECTORY  use a prepared folder containing the GGUF model
  --check-model          check model availability without loading it
  --                     treat remaining arguments as file paths
  -h, --help             show this help

Environment:
  WAI_MODELS_ROOT          model install root (Application Support by default)
  OPENRAMBLE_SUPPORT_ROOT  support folder override for `last`, `history`, `listen`, and `meetings`
  OPENRAMBLE_DEFAULTS_SUITE preferences suite override for `dictionary` subcommand (default: is.waiwai.dictation)
"""

let lastUsage = """
Usage: openramble last [--json] [--include-empty]

Prints the most recent dictated take from local History, completely offline.
"""

let historyUsage = """
Usage: openramble search <query> [--limit N] [--json]
       openramble history search <query> [--limit N] [--json]

Searches saved dictations and meeting transcripts offline (case-insensitive substring and token match).
"""

let listenUsage = """
Usage: openramble listen [--timeout SEC] [--json]

Triggers a local hands-free take in the running OpenRamble Mac app over Darwin
distributed notifications (no network sockets) and prints the finished take.
"""

let meetingsUsage = """
Usage: openramble meetings list [--json] [--limit N] [--completed-only]
       openramble meetings get <id|latest> [--format markdown|json|txt]
       openramble meetings path <id|latest>

Reads local OpenRamble recordings directly from Application Support, completely offline.
"""

let dictionaryUsage = """
Usage: openramble dictionary list [--json]
       openramble dictionary add <written> [--spoken <phrase>] [--no-inflect] [--no-phonetic] [--no-boost]
       openramble dictionary snippet <trigger> <expansion>
       openramble dictionary remove <spoken>
       openramble dictionary remove-snippet <trigger>
       openramble dictionary import <file.json | -> [--json]
       openramble dictionary export [file.json]
       openramble dictionary link [--qr] [--qr-png PATH]

Reads and updates your local OpenRamble dictionary and voice snippets offline, and notifies the running Mac app to reload immediately.
"""

enum MeetingsCommand: Sendable {
    case help
    case list(json: Bool, limit: Int?, completedOnly: Bool)
    case get(query: String, format: MeetingOutputFormat)
    case path(query: String)
}

enum MeetingOutputFormat: String, Sendable {
    case markdown
    case json
    case txt
}

func parseMeetingsCommand(_ arguments: [String]) throws -> MeetingsCommand {
    var args = arguments[...]
    guard let sub = args.popFirst() else { return .help }
    switch sub {
    case "-h", "--help", "help":
        return .help
    case "list":
        var json = false
        var limit: Int?
        var completedOnly = false
        while let arg = args.popFirst() {
            switch arg {
            case "--json":
                json = true
            case "--completed-only":
                completedOnly = true
            case "--limit":
                guard let raw = args.popFirst(), let parsed = Int(raw), parsed > 0 else {
                    throw CLIError(code: 64, message: "--limit requires a positive integer")
                }
                limit = parsed
            case "-h", "--help":
                return .help
            default:
                throw CLIError(code: 64, message: "Unknown option for meetings list: \(arg)")
            }
        }
        return .list(json: json, limit: limit, completedOnly: completedOnly)
    case "get":
        var query: String?
        var format: MeetingOutputFormat = .markdown
        while let arg = args.popFirst() {
            switch arg {
            case "--format":
                guard let raw = args.popFirst(), let parsed = MeetingOutputFormat(rawValue: raw.lowercased()) else {
                    throw CLIError(code: 64, message: "--format must be markdown, json, or txt")
                }
                format = parsed
            case "-h", "--help":
                return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for meetings get: \(arg)")
                }
                guard query == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                query = arg
            }
        }
        guard let query else {
            throw CLIError(code: 64, message: "Specify a recording ID (or 'latest').\n\n\(meetingsUsage)")
        }
        return .get(query: query, format: format)
    case "path":
        var query: String?
        while let arg = args.popFirst() {
            switch arg {
            case "-h", "--help":
                return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for meetings path: \(arg)")
                }
                guard query == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                query = arg
            }
        }
        guard let query else {
            throw CLIError(code: 64, message: "Specify a recording ID (or 'latest').\n\n\(meetingsUsage)")
        }
        return .path(query: query)
    default:
        throw CLIError(code: 64, message: "Unknown meetings subcommand: \(sub)\n\n\(meetingsUsage)")
    }
}

func resolveSupportBase() throws -> URL {
    if let override = ProcessInfo.processInfo.environment["OPENRAMBLE_SUPPORT_ROOT"], !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        return appSupport
    }
    throw CLIError(code: 70, message: "Could not locate Application Support directory.")
}

func resolveRecordingsRoot() throws -> URL {
    try resolveSupportBase().appending(path: "OpenRamble/Recordings", directoryHint: .isDirectory)
}

func resolveHistoryRoot() throws -> URL {
    try resolveSupportBase().appending(path: "OpenRamble/History", directoryHint: .isDirectory)
}

// MARK: - Dictation History & Listen CLI

struct CLIDictationRecord: Codable, Sendable {
    let id: String
    let text: String
    let timestamp: Date
    let durationSeconds: Double?
    let language: String?
    let app: String?
    let appCategory: ApplicationCategory?
    let isKept: Bool
    let audioPath: String?
}

func makeCLIDictationRecord(_ entry: HistoryEntry, store: DictationHistoryStore) -> CLIDictationRecord {
    let audioURL = store.audioURL(for: entry)
    let duration = entry.durationSeconds ?? audioURL.flatMap(DictationHistoryStore.wavDurationSeconds(at:))
    let app = entry.appName ?? entry.appCategory?.rawValue
    return CLIDictationRecord(
        id: entry.id.uuidString,
        text: entry.text,
        timestamp: entry.date,
        durationSeconds: duration,
        language: entry.language,
        app: app,
        appCategory: entry.appCategory,
        isKept: entry.isKept,
        audioPath: audioURL?.path
    )
}

func writeJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    try FileHandle.standardOutput.write(contentsOf: data)
    try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
}

func formatDurationBrief(_ seconds: Double?) -> String {
    guard let seconds, seconds >= 0 else { return "-" }
    return MeetingTranscriptFormatter.timestamp(seconds)
}

enum LastCommand: Sendable {
    case help
    case show(json: Bool, includeEmpty: Bool)
}

func parseLastCommand(_ arguments: [String]) throws -> LastCommand {
    var args = arguments[...]
    var json = false
    var includeEmpty = false
    while let arg = args.popFirst() {
        switch arg {
        case "--json":
            json = true
        case "--include-empty":
            includeEmpty = true
        case "-h", "--help", "help":
            return .help
        default:
            throw CLIError(code: 64, message: "Unknown option for last: \(arg)\n\n\(lastUsage)")
        }
    }
    return .show(json: json, includeEmpty: includeEmpty)
}

func runLast(_ command: LastCommand) throws -> Int32 {
    switch command {
    case .help:
        print(lastUsage)
        return 0
    case let .show(asJSON, includeEmpty):
        let root = try resolveHistoryRoot()
        let store = DictationHistoryStore(directory: root)
        let entries = store.load()
        let chosen = includeEmpty
            ? entries.first
            : (entries.first(where: { !$0.text.isEmpty }) ?? entries.first)
        guard let entry = chosen else {
            throw CLIError(code: 66, message: "No dictations found in \(root.path).")
        }
        let record = makeCLIDictationRecord(entry, store: store)
        if asJSON {
            try writeJSON(record)
        } else {
            try FileHandle.standardOutput.write(contentsOf: Data((record.text + "\n").utf8))
        }
        return 0
    }
}

enum HistoryCommand: Sendable {
    case help
    case search(query: String, limit: Int?, json: Bool)
}

func parseHistoryCommand(_ arguments: [String]) throws -> HistoryCommand {
    var args = arguments[...]
    guard let sub = args.popFirst() else { return .help }
    switch sub {
    case "-h", "--help", "help":
        return .help
    case "search":
        var json = false
        var limit: Int?
        var queryParts: [String] = []
        while let arg = args.popFirst() {
            switch arg {
            case "--json":
                json = true
            case "--limit":
                guard let raw = args.popFirst(), let parsed = Int(raw), parsed > 0 else {
                    throw CLIError(code: 64, message: "--limit requires a positive integer")
                }
                limit = parsed
            case "-h", "--help":
                return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for history search: \(arg)")
                }
                queryParts.append(arg)
            }
        }
        let query = queryParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw CLIError(code: 64, message: "Specify a search query.\n\n\(historyUsage)")
        }
        return .search(query: query, limit: limit, json: json)
    default:
        throw CLIError(code: 64, message: "Unknown history subcommand: \(sub)\n\n\(historyUsage)")
    }
}

func searchHistoryEntries(_ entries: [HistoryEntry], query: String) -> [HistoryEntry] {
    let loweredQuery = query.lowercased()
    let tokens = loweredQuery.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !tokens.isEmpty else { return [] }

    var exactMatches: [HistoryEntry] = []
    var tokenMatches: [HistoryEntry] = []

    for entry in entries {
        let haystack = [entry.text, entry.appName ?? "", entry.appCategory?.rawValue ?? ""]
            .joined(separator: " ")
            .lowercased()
        if haystack.contains(loweredQuery) {
            exactMatches.append(entry)
        } else if tokens.count > 1, tokens.allSatisfy({ haystack.contains($0) }) {
            tokenMatches.append(entry)
        }
    }
    return exactMatches + tokenMatches
}

struct CLISearchRecord: Codable, Sendable {
    let kind: String
    let id: String
    let text: String
    let timestamp: Date
    let durationSeconds: Double?
    let language: String?
    let app: String?
    let title: String?
    let speaker: String?
    let startSeconds: Double?
    let endSeconds: Double?
}

func searchUnifiedRecords(query: String, limit: Int?) throws -> [CLISearchRecord] {
    let loweredQuery = query.lowercased()
    let tokens = loweredQuery.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !tokens.isEmpty else { return [] }

    var results: [CLISearchRecord] = []
    if let histRoot = try? resolveHistoryRoot() {
        let store = DictationHistoryStore(directory: histRoot)
        for entry in searchHistoryEntries(store.load(), query: query) {
            let record = makeCLIDictationRecord(entry, store: store)
            results.append(CLISearchRecord(
                kind: "dictation",
                id: record.id,
                text: record.text,
                timestamp: record.timestamp,
                durationSeconds: record.durationSeconds,
                language: record.language,
                app: record.app,
                title: nil,
                speaker: nil,
                startSeconds: nil,
                endSeconds: nil
            ))
        }
    }
    if let recRoot = try? resolveRecordingsRoot() {
        let meetings = loadLocalMeetings(from: recRoot)
        for meeting in meetings {
            let utterances = loadLocalTranscript(for: meeting.id, from: recRoot)
            for utterance in utterances where !utterance.isFailed {
                let speaker = MeetingTranscriptFormatter.speakerDisplayName(
                    for: utterance,
                    speakerNames: meeting.speakerNames
                )
                let haystack = [utterance.text, meeting.title ?? "", speaker]
                    .joined(separator: " ")
                    .lowercased()
                let matches = haystack.contains(loweredQuery)
                    || (tokens.count > 1 && tokens.allSatisfy { haystack.contains($0) })
                guard matches else { continue }
                results.append(CLISearchRecord(
                    kind: "meeting",
                    id: meeting.id.uuidString,
                    text: utterance.text,
                    timestamp: meeting.startedAt,
                    durationSeconds: max(0, utterance.end - utterance.start),
                    language: nil,
                    app: nil,
                    title: meeting.title,
                    speaker: speaker,
                    startSeconds: utterance.start,
                    endSeconds: utterance.end
                ))
            }
        }
    }
    results.sort { $0.timestamp > $1.timestamp }
    return limit.map { Array(results.prefix($0)) } ?? results
}

func runHistory(_ command: HistoryCommand) throws -> Int32 {
    switch command {
    case .help:
        print(historyUsage)
        return 0
    case let .search(query, limit, asJSON):
        let records = try searchUnifiedRecords(query: query, limit: limit)
        if asJSON {
            try writeJSON(records)
        } else {
            let iso = ISO8601DateFormatter()
            for record in records {
                let singleLine = record.text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                let label = record.app ?? record.title ?? record.speaker ?? "-"
                let line = "\(record.kind)\t\(iso.string(from: record.timestamp))\t\(formatDurationBrief(record.durationSeconds))\t\(label)\t\(singleLine)\n"
                try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
            }
        }
        return 0
    }
}

enum ListenCommand: Sendable {
    case help
    case listen(timeoutSeconds: Double, json: Bool)
}

func parseListenCommand(_ arguments: [String]) throws -> ListenCommand {
    var args = arguments[...]
    var timeoutSeconds: Double = 120
    var json = false
    while let arg = args.popFirst() {
        switch arg {
        case "--json":
            json = true
        case "--timeout":
            guard let raw = args.popFirst(), let parsed = Double(raw), parsed.isFinite, parsed > 0 else {
                throw CLIError(code: 64, message: "--timeout requires a positive number of seconds")
            }
            timeoutSeconds = parsed
        case "-h", "--help", "help":
            return .help
        default:
            throw CLIError(code: 64, message: "Unknown option for listen: \(arg)\n\n\(listenUsage)")
        }
    }
    return .listen(timeoutSeconds: timeoutSeconds, json: json)
}

func isOpenRambleAppRunning() -> Bool {
    if ProcessInfo.processInfo.environment["OPENRAMBLE_ASSUME_RUNNING"] == "1" {
        return true
    }
    if let override = ProcessInfo.processInfo.environment["OPENRAMBLE_LISTEN_BUNDLE_ID"], !override.isEmpty {
        return !NSRunningApplication.runningApplications(withBundleIdentifier: override).isEmpty
    }
    let bundleIDs = ["is.waiwai.dictation", "is.waiwai.dictation.dev"]
    return bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
}

private final class ListenNotificationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false

    func markSignalled() {
        lock.withLock { signalled = true }
    }

    func consume() -> Bool {
        lock.withLock {
            let value = signalled
            signalled = false
            return value
        }
    }
}

func runListen(_ command: ListenCommand) async throws -> Int32 {
    switch command {
    case .help:
        print(listenUsage)
        return 0
    case let .listen(timeoutSeconds, asJSON):
        guard isOpenRambleAppRunning() else {
            throw CLIError(
                code: 69,
                message: "OpenRamble is not running. Launch OpenRamble first (for example: open -a OpenRamble), then retry `openramble listen`."
            )
        }
        let root = try resolveHistoryRoot()
        let store = DictationHistoryStore(directory: root)
        let baselineID = store.load().first?.id
        let startedAt = Date()

        let wakeFlag = ListenNotificationFlag()
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(
            forName: Notification.Name(DictionarySyncLink.dictationCompletedNotificationName),
            object: nil,
            queue: nil
        ) { _ in
            wakeFlag.markSignalled()
        }
        defer { center.removeObserver(observer) }

        center.postNotificationName(
            Notification.Name(DictionarySyncLink.listenRequestNotificationName),
            object: UUID().uuidString,
            userInfo: nil,
            deliverImmediately: true
        )
        diagnostic("Listening via OpenRamble… finish speaking with your hotkey (timeout: \(Int(timeoutSeconds.rounded(.up)))s).")

        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int((timeoutSeconds * 1_000).rounded(.up))))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            _ = wakeFlag.consume()
            if let newest = store.load().first,
               newest.id != baselineID,
               newest.date >= startedAt.addingTimeInterval(-2.0) {
                let record = makeCLIDictationRecord(newest, store: store)
                if asJSON {
                    try writeJSON(record)
                } else {
                    try FileHandle.standardOutput.write(contentsOf: Data((record.text + "\n").utf8))
                }
                return 0
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CLIError(
            code: 124,
            message: "Timed out after \(Int(timeoutSeconds.rounded(.up)))s waiting for a dictation. Finish speaking with your OpenRamble hotkey or increase --timeout."
        )
    }
}

func loadLocalMeetings(from root: URL) -> [MeetingRecordingMetadata] {
    let manager = FileManager.default
    guard let entries = try? manager.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    ) else { return [] }
    let decoder = MeetingRecordingCoding.decoder()
    return entries
        .compactMap { entry -> MeetingRecordingMetadata? in
            guard UUID(uuidString: entry.lastPathComponent) != nil else { return nil }
            let metaURL = entry.appending(path: "meta.json")
            guard let data = manager.contents(atPath: metaURL.path) else { return nil }
            return try? decoder.decode(MeetingRecordingMetadata.self, from: data)
        }
        .sorted { $0.startedAt > $1.startedAt }
}

func loadLocalTranscript(for id: UUID, from root: URL) -> [MeetingUtterance] {
    let transcriptURL = root.appending(path: id.uuidString).appending(path: "transcript.json")
    guard let data = FileManager.default.contents(atPath: transcriptURL.path),
          let decoded = try? MeetingRecordingCoding.decoder().decode(MeetingTranscript.self, from: data) else {
        return []
    }
    return decoded.utterances
}

struct CLIMeetingSummaryRow: Codable {
    let id: String
    let title: String?
    let startedAt: Date
    let durationSeconds: Double
    let isMeeting: Bool
    let isImported: Bool
    let captureKind: RecordingCaptureKind
    let transcriptionState: MeetingTranscriptionState
    let hasSummary: Bool
    let speakerNames: [String: String]
    let directory: String
}

struct CLIMeetingExport: Codable {
    let metadata: MeetingRecordingMetadata
    let utterances: [MeetingUtterance]
}

func resolveMeeting(
    query: String,
    in meetings: [MeetingRecordingMetadata],
    root: URL
) throws -> MeetingRecordingMetadata {
    if query.lowercased() == "latest" {
        guard let newest = meetings.first else {
            throw CLIError(code: 66, message: "No recordings found in \(root.path).")
        }
        return newest
    }
    let lowered = query.lowercased()
    let matches = meetings.filter { $0.id.uuidString.lowercased().hasPrefix(lowered) }
    guard let first = matches.first else {
        throw CLIError(code: 66, message: "No recording matches '\(query)'.")
    }
    guard matches.count == 1 else {
        throw CLIError(code: 64, message: "Prefix '\(query)' matches \(matches.count) recordings; pass more characters.")
    }
    return first
}

func runMeetings(_ command: MeetingsCommand) throws -> Int32 {
    if case .help = command {
        print(meetingsUsage)
        return 0
    }
    let root = try resolveRecordingsRoot()
    let meetings = loadLocalMeetings(from: root)

    switch command {
    case .help:
        return 0
    case let .list(asJSON, limit, completedOnly):
        let filtered = completedOnly ? meetings.filter { $0.transcriptionState == .complete } : meetings
        let slice = limit.map { Array(filtered.prefix($0)) } ?? filtered
        if asJSON {
            let rows = slice.map { meta in
                CLIMeetingSummaryRow(
                    id: meta.id.uuidString,
                    title: meta.title,
                    startedAt: meta.startedAt,
                    durationSeconds: meta.duration,
                    isMeeting: meta.isMeeting,
                    isImported: meta.isImported,
                    captureKind: meta.captureKind,
                    transcriptionState: meta.transcriptionState,
                    hasSummary: meta.summary != nil,
                    speakerNames: meta.speakerNames,
                    directory: root.appending(path: meta.id.uuidString, directoryHint: .isDirectory).path
                )
            }
            let data = try MeetingRecordingCoding.encoder().encode(rows)
            try FileHandle.standardOutput.write(contentsOf: data)
            try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
        } else {
            let iso = ISO8601DateFormatter()
            for meta in slice {
                let title = meta.title ?? "(untitled)"
                let summaryTag = meta.summary != nil ? " [summary]" : ""
                let line = "\(meta.id.uuidString)\t\(iso.string(from: meta.startedAt))\t\(MeetingTranscriptFormatter.timestamp(meta.duration))\t\(title)\(summaryTag)\n"
                try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
            }
        }
        return 0
    case let .get(query, format):
        let target = try resolveMeeting(query: query, in: meetings, root: root)
        let utterances = loadLocalTranscript(for: target.id, from: root)
        switch format {
        case .markdown:
            let md = MeetingTranscriptFormatter.agentMarkdown(metadata: target, utterances: utterances)
            try FileHandle.standardOutput.write(contentsOf: Data(md.utf8))
        case .txt:
            let txt = MeetingTranscriptFormatter.plainText(
                utterances,
                speakers: !target.isImported,
                speakerNames: target.speakerNames
            )
            try FileHandle.standardOutput.write(contentsOf: Data((txt + "\n").utf8))
        case .json:
            let payload = CLIMeetingExport(metadata: target, utterances: utterances)
            let data = try MeetingRecordingCoding.encoder().encode(payload)
            try FileHandle.standardOutput.write(contentsOf: data)
            try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
        }
        return 0
    case let .path(query):
        let target = try resolveMeeting(query: query, in: meetings, root: root)
        let dir = root.appending(path: target.id.uuidString, directoryHint: .isDirectory).path
        try FileHandle.standardOutput.write(contentsOf: Data((dir + "\n").utf8))
        return 0
    }
}

// MARK: - Dictionary CLI

enum DictionaryCommand: Sendable {
    case help
    case list(json: Bool)
    case add(spoken: String, written: String, inflects: Bool, noAcousticBoost: Bool, allowsPhoneticMatching: Bool)
    case snippet(trigger: String, expansion: String)
    case remove(spoken: String)
    case removeSnippet(trigger: String)
    case `import`(source: String, json: Bool)
    case export(destination: String?)
    case link(qr: Bool, qrPNG: String?)
}

func parseDictionaryCommand(_ arguments: [String]) throws -> DictionaryCommand {
    var args = arguments[...]
    guard let sub = args.popFirst() else { return .help }
    switch sub {
    case "-h", "--help", "help":
        return .help
    case "list":
        var json = false
        while let arg = args.popFirst() {
            switch arg {
            case "--json": json = true
            case "-h", "--help": return .help
            default: throw CLIError(code: 64, message: "Unknown option for dictionary list: \(arg)")
            }
        }
        return .list(json: json)
    case "add":
        var written: String?
        var spoken: String?
        var inflects = true
        var noAcousticBoost = false
        var allowsPhoneticMatching = true
        while let arg = args.popFirst() {
            switch arg {
            case "--spoken":
                guard let value = args.popFirst(), !value.isEmpty else {
                    throw CLIError(code: 64, message: "--spoken requires a value")
                }
                spoken = value
            case "--no-inflect":
                inflects = false
            case "--no-boost":
                noAcousticBoost = true
            case "--no-phonetic":
                allowsPhoneticMatching = false
            case "-h", "--help":
                return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for dictionary add: \(arg)")
                }
                guard written == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                written = arg
            }
        }
        guard let written = written?.trimmingCharacters(in: .whitespacesAndNewlines), !written.isEmpty else {
            throw CLIError(code: 64, message: "Specify the written form to add.\n\n\(dictionaryUsage)")
        }
        let resolvedSpoken = (spoken ?? written).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedSpoken.isEmpty else {
            throw CLIError(code: 64, message: "--spoken cannot be empty")
        }
        return .add(
            spoken: resolvedSpoken,
            written: written,
            inflects: inflects,
            noAcousticBoost: noAcousticBoost,
            allowsPhoneticMatching: allowsPhoneticMatching
        )
    case "snippet":
        var positional: [String] = []
        while let arg = args.popFirst() {
            switch arg {
            case "-h", "--help": return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for dictionary snippet: \(arg)")
                }
                positional.append(arg)
            }
        }
        guard positional.count == 2 else {
            throw CLIError(code: 64, message: "Usage: openramble dictionary snippet <trigger> <expansion>")
        }
        let trigger = positional[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let expansion = positional[1]
        guard !trigger.isEmpty, !expansion.isEmpty else {
            throw CLIError(code: 64, message: "Both trigger and expansion must be non-empty.")
        }
        return .snippet(trigger: trigger, expansion: expansion)
    case "remove":
        var spoken: String?
        while let arg = args.popFirst() {
            switch arg {
            case "-h", "--help": return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for dictionary remove: \(arg)")
                }
                guard spoken == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                spoken = arg
            }
        }
        guard let spoken = spoken?.trimmingCharacters(in: .whitespacesAndNewlines), !spoken.isEmpty else {
            throw CLIError(code: 64, message: "Specify the spoken phrase to remove.")
        }
        return .remove(spoken: spoken)
    case "remove-snippet":
        var trigger: String?
        while let arg = args.popFirst() {
            switch arg {
            case "-h", "--help": return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for dictionary remove-snippet: \(arg)")
                }
                guard trigger == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                trigger = arg
            }
        }
        guard let trigger = trigger?.trimmingCharacters(in: .whitespacesAndNewlines), !trigger.isEmpty else {
            throw CLIError(code: 64, message: "Specify the snippet trigger to remove.")
        }
        return .removeSnippet(trigger: trigger)
    case "import":
        var source: String?
        var json = false
        while let arg = args.popFirst() {
            switch arg {
            case "--json": json = true
            case "-h", "--help": return .help
            default:
                if arg != "-", arg.hasPrefix("-") {
                    throw CLIError(code: 64, message: "Unknown option for dictionary import: \(arg)")
                }
                guard source == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                source = arg
            }
        }
        guard let source else {
            throw CLIError(code: 64, message: "Specify a JSON file path or '-' for stdin.")
        }
        return .import(source: source, json: json)
    case "export":
        var destination: String?
        while let arg = args.popFirst() {
            switch arg {
            case "-h", "--help": return .help
            default:
                guard !arg.hasPrefix("-") else {
                    throw CLIError(code: 64, message: "Unknown option for dictionary export: \(arg)")
                }
                guard destination == nil else {
                    throw CLIError(code: 64, message: "Unexpected extra argument: \(arg)")
                }
                destination = arg
            }
        }
        return .export(destination: destination)
    case "link":
        var qr = false
        var qrPNG: String?
        while let arg = args.popFirst() {
            switch arg {
            case "--qr": qr = true
            case "--qr-png":
                guard let path = args.popFirst(), !path.isEmpty else {
                    throw CLIError(code: 64, message: "--qr-png requires a file path")
                }
                qrPNG = path
            case "-h", "--help": return .help
            default: throw CLIError(code: 64, message: "Unknown option for dictionary link: \(arg)")
            }
        }
        return .link(qr: qr, qrPNG: qrPNG)
    default:
        throw CLIError(code: 64, message: "Unknown dictionary subcommand: \(sub)\n\n\(dictionaryUsage)")
    }
}

struct CLIDictionaryMutationSummary: Codable {
    let addedWords: Int
    let updatedWords: Int
    let addedSnippets: Int
    let updatedSnippets: Int
    let totalWords: Int
    let totalSnippets: Int
}

func resolveDictionaryDefaults() throws -> (suite: String, defaults: UserDefaults) {
    let suite = ProcessInfo.processInfo.environment["OPENRAMBLE_DEFAULTS_SUITE"]
        .flatMap { $0.isEmpty ? nil : $0 }
        ?? "is.waiwai.dictation"
    // Foundation rejects passing the process's own bundle identifier to
    // `UserDefaults(suiteName:)`. When `openramble-cli` runs from inside
    // `OpenRamble.app/Contents/MacOS/`, its main bundle ID IS `is.waiwai.dictation`,
    // so `UserDefaults.standard` opens the exact same preferences domain.
    if suite == Bundle.main.bundleIdentifier {
        return (suite, .standard)
    }
    guard let defaults = UserDefaults(suiteName: suite) else {
        throw CLIError(code: 70, message: "Could not open preferences suite '\(suite)'.")
    }
    return (suite, defaults)
}

func notifyDictionaryChanged(suite: String) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name(DictionarySyncLink.changeNotificationName),
        object: suite,
        userInfo: nil,
        deliverImmediately: true
    )
}

func runDictionary(_ command: DictionaryCommand) throws -> Int32 {
    if case .help = command {
        print(dictionaryUsage)
        return 0
    }
    let (suite, defaults) = try resolveDictionaryDefaults()
    let replacementsStore = ReplacementsStore(defaults: defaults, key: "replacements")
    let snippetsStore = SnippetsStore(defaults: defaults, key: "voiceSnippets")

    let loadedWords = replacementsStore.load()
    if let problem = loadedWords.problem {
        throw CLIError(code: 65, message: problem.message)
    }
    let loadedSnippets = snippetsStore.load()
    if let problem = loadedSnippets.problem {
        throw CLIError(code: 65, message: problem.message)
    }

    switch command {
    case .help:
        return 0
    case let .list(asJSON):
        if asJSON {
            let data = try DictionaryTransfer.export(loadedWords.replacements, snippets: loadedSnippets.snippets)
            try FileHandle.standardOutput.write(contentsOf: data)
            try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
        } else {
            for item in loadedWords.replacements {
                let line = "word\t\(item.spoken)\t\(item.written)\n"
                try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
            }
            for snippet in loadedSnippets.snippets {
                let escaped = snippet.expansion.replacingOccurrences(of: "\n", with: "\\n")
                let line = "snippet\t\(snippet.trigger)\t\(escaped)\n"
                try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
            }
        }
        return 0
    case let .add(spoken, written, inflects, noAcousticBoost, allowsPhoneticMatching):
        let entry = DictionaryReplacement(
            spoken: spoken,
            written: written,
            inflects: inflects,
            noAcousticBoost: noAcousticBoost,
            allowsPhoneticMatching: allowsPhoneticMatching
        )
        let merged = DictionaryTransfer.merge(existing: loadedWords.replacements, imported: [entry])
        if merged.added + merged.updated > 0 {
            try replacementsStore.save(merged.replacements)
            notifyDictionaryChanged(suite: suite)
        }
        let status = merged.added > 0 ? "Added" : (merged.updated > 0 ? "Updated" : "Already present")
        try FileHandle.standardOutput.write(contentsOf: Data("\(status): \(spoken) -> \(written)\n".utf8))
        return 0
    case let .snippet(trigger, expansion):
        let merged = DictionaryTransfer.mergeSnippets(
            existing: loadedSnippets.snippets,
            imported: [VoiceSnippet(trigger: trigger, expansion: expansion)]
        )
        if merged.added + merged.updated > 0 {
            try snippetsStore.save(merged.snippets)
            notifyDictionaryChanged(suite: suite)
        }
        let status = merged.added > 0 ? "Added snippet" : (merged.updated > 0 ? "Updated snippet" : "Snippet already present")
        try FileHandle.standardOutput.write(contentsOf: Data("\(status): \(trigger)\n".utf8))
        return 0
    case let .remove(spoken):
        let lowered = spoken.lowercased()
        let remaining = loadedWords.replacements.filter { $0.spoken.lowercased() != lowered }
        let removed = loadedWords.replacements.count - remaining.count
        if removed > 0 {
            try replacementsStore.save(remaining)
            notifyDictionaryChanged(suite: suite)
            try FileHandle.standardOutput.write(contentsOf: Data("Removed \(removed) entry(s).\n".utf8))
        } else {
            try FileHandle.standardOutput.write(contentsOf: Data("No matching entry for '\(spoken)'.\n".utf8))
        }
        return 0
    case let .removeSnippet(trigger):
        let lowered = trigger.lowercased()
        let remaining = loadedSnippets.snippets.filter { $0.trigger.lowercased() != lowered }
        let removed = loadedSnippets.snippets.count - remaining.count
        if removed > 0 {
            try snippetsStore.save(remaining)
            notifyDictionaryChanged(suite: suite)
            try FileHandle.standardOutput.write(contentsOf: Data("Removed \(removed) snippet(s).\n".utf8))
        } else {
            try FileHandle.standardOutput.write(contentsOf: Data("No matching snippet for '\(trigger)'.\n".utf8))
        }
        return 0
    case let .import(source, asJSON):
        let rawData: Data
        if source == "-" {
            rawData = (try FileHandle.standardInput.readToEnd()) ?? Data()
        } else {
            do {
                rawData = try LocalFile.read(URL(fileURLWithPath: source))
            } catch {
                throw CLIError(code: 66, message: "Could not read '\(source)': \(error.localizedDescription)")
            }
        }
        let bundle: DictionaryTransfer.BundleContent
        do {
            bundle = try DictionaryTransfer.readBundle(rawData)
        } catch {
            throw CLIError(
                code: 65,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
        let mergedWords = DictionaryTransfer.merge(existing: loadedWords.replacements, imported: bundle.replacements)
        let mergedSnippets = DictionaryTransfer.mergeSnippets(existing: loadedSnippets.snippets, imported: bundle.snippets)
        var changed = false
        if mergedWords.added + mergedWords.updated > 0 {
            try replacementsStore.save(mergedWords.replacements)
            changed = true
        }
        if mergedSnippets.added + mergedSnippets.updated > 0 {
            try snippetsStore.save(mergedSnippets.snippets)
            changed = true
        }
        if changed {
            notifyDictionaryChanged(suite: suite)
        }
        let summary = CLIDictionaryMutationSummary(
            addedWords: mergedWords.added,
            updatedWords: mergedWords.updated,
            addedSnippets: mergedSnippets.added,
            updatedSnippets: mergedSnippets.updated,
            totalWords: mergedWords.replacements.count,
            totalSnippets: mergedSnippets.snippets.count
        )
        if asJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(summary))
            try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
        } else {
            let line = "Imported: +\(summary.addedWords) words (\(summary.updatedWords) updated), +\(summary.addedSnippets) snippets (\(summary.updatedSnippets) updated). Total: \(summary.totalWords) words, \(summary.totalSnippets) snippets.\n"
            try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
        }
        return 0
    case let .export(destination):
        let data = try DictionaryTransfer.export(loadedWords.replacements, snippets: loadedSnippets.snippets)
        if let destination {
            let url = URL(fileURLWithPath: destination)
            try data.write(to: url, options: .atomic)
            diagnostic("Exported \(loadedWords.replacements.count) words and \(loadedSnippets.snippets.count) snippets to \(url.path)")
        } else {
            try FileHandle.standardOutput.write(contentsOf: data)
            try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
        }
        return 0
    case let .link(qr, qrPNG):
        let url = try DictionarySyncLink.encode(loadedWords.replacements, snippets: loadedSnippets.snippets)
        let text = url.absoluteString
        if text.count > DictionarySyncLink.recommendedQRMaxLength {
            diagnostic("Note: link is \(text.count) characters (large for a single QR code). Use AirDrop with `openramble dictionary export` if your camera cannot scan it.")
        }
        if let qrPNG {
            try writeQRPNG(for: text, to: URL(fileURLWithPath: qrPNG))
            diagnostic("Saved QR code: \(qrPNG)")
        }
        if qr {
            let art = try renderTerminalQR(for: text)
            try FileHandle.standardOutput.write(contentsOf: Data((art + "\n").utf8))
        }
        try FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
        return 0
    }
}

func makeQRMatrix(for text: String) throws -> [[Bool]] {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else {
        throw CLIError(code: 70, message: "Could not generate QR code.")
    }
    let width = Int(output.extent.width.rounded())
    let height = Int(output.extent.height.rounded())
    guard width > 0, height > 0 else {
        throw CLIError(code: 70, message: "Generated QR code is empty.")
    }
    var pixels = [UInt8](repeating: 255, count: width * height)
    let context = CIContext()
    context.render(
        output,
        toBitmap: &pixels,
        rowBytes: width,
        bounds: output.extent,
        format: .L8,
        colorSpace: CGColorSpaceCreateDeviceGray()
    )
    var matrix: [[Bool]] = []
    matrix.reserveCapacity(height)
    for y in 0..<height {
        var row: [Bool] = []
        row.reserveCapacity(width)
        for x in 0..<width {
            row.append(pixels[y * width + x] < 128)
        }
        matrix.append(row)
    }
    return matrix
}

func renderTerminalQR(for text: String) throws -> String {
    let core = try makeQRMatrix(for: text)
    let quiet = 2
    let size = core.count + quiet * 2
    let padded: [[Bool]] = (0..<size).map { y in
        (0..<size).map { x in
            let cy = y - quiet
            let cx = x - quiet
            guard cy >= 0, cy < core.count, cx >= 0, cx < core[cy].count else { return false }
            return core[cy][cx]
        }
    }
    // Render black modules on a white background using Unicode half-blocks so
    // both dark and light terminals scan reliably with any phone camera.
    let prefix = "\u{1B}[30;47m"
    let suffix = "\u{1B}[0m"
    var lines: [String] = []
    var y = 0
    while y < size {
        var line = prefix
        for x in 0..<size {
            let topDark = padded[y][x]
            let bottomDark = (y + 1 < size) ? padded[y + 1][x] : false
            switch (topDark, bottomDark) {
            case (true, true): line.append("█")
            case (true, false): line.append("▀")
            case (false, true): line.append("▄")
            case (false, false): line.append(" ")
            }
        }
        line.append(suffix)
        lines.append(line)
        y += 2
    }
    return lines.joined(separator: "\n")
}

func writeQRPNG(for text: String, to destination: URL) throws {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else {
        throw CLIError(code: 70, message: "Could not generate QR code.")
    }
    let quiet: CGFloat = 4
    let scale: CGFloat = 10
    let paddedExtent = output.extent.insetBy(dx: -quiet, dy: -quiet)
    let white = CIImage(color: CIColor.white).cropped(to: paddedExtent)
    let composited = output.composited(over: white)
    let scaled = composited.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let context = CIContext()
    guard let cgImage = context.createCGImage(scaled, from: scaled.extent),
          let sink = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CLIError(code: 70, message: "Could not write QR PNG to \(destination.path).")
    }
    CGImageDestinationAddImage(sink, cgImage, nil)
    guard CGImageDestinationFinalize(sink) else {
        throw CLIError(code: 70, message: "Could not finalize QR PNG at \(destination.path).")
    }
}

struct CLIError: Error {
    let code: Int32
    let message: String
}

struct Options: Sendable {
    var files: [String] = []
    var modelDirectory: String?
    var outputDirectory: String?
    var format: TranscriptFormat = .txt
    var checkModel = false
    var diarize = false
    var hebrew = false
    var help = false

    init(_ arguments: [String]) throws {
        var args = arguments[...]
        var positional = false
        func value(_ option: String) throws -> String {
            guard let value = args.popFirst(), !value.isEmpty else {
                throw CLIError(code: 64, message: "\(option) requires a value")
            }
            return value
        }
        while let arg = args.popFirst() {
            if positional { files.append(arg); continue }
            switch arg {
            case "--help", "-h": help = true
            case "--": positional = true
            case "--check-model": checkModel = true
            case "--diarize": diarize = true
            case "--hebrew": hebrew = true
            case "--model-dir": modelDirectory = try value(arg)
            case "--output-dir": outputDirectory = try value(arg)
            case "--format":
                let name = try value(arg)
                guard let format = TranscriptFormat(rawValue: name) else {
                    throw CLIError(code: 64, message: "Unknown format: \(name)")
                }
                self.format = format
            default:
                guard !arg.hasPrefix("-") else { throw CLIError(code: 64, message: "Unknown option: \(arg)") }
                files.append(arg)
            }
        }
        guard help || checkModel || !files.isEmpty else { throw CLIError(code: 64, message: usage) }
        guard files.count <= 1 || outputDirectory != nil else {
            throw CLIError(code: 64, message: "Use --output-dir for multiple files so each keeps its own transcript.")
        }
    }
}

func resolveEngineDirectory(explicit: String?, hebrew: Bool) async throws -> URL {
    if let explicit {
        let url = URL(fileURLWithPath: explicit, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        guard files.filter({ $0.pathExtension.lowercased() == "gguf" }).count == 1 else {
            throw CLIError(code: 69, message: "The model directory must contain exactly one readable GGUF model.")
        }
        return url
    }
    let root = ProcessInfo.processInfo.environment["WAI_MODELS_ROOT"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
    if hebrew {
        // The main model does not hear Hebrew, and the app chooses between
        // the two by the keyboard. A file has no keyboard, so it is said here.
        let manifest = try ModelManifest.bundledHebrew()
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        guard await ModelStore(manifest: manifest, layout: layout).inspectInstalledState().isReady else {
            throw CLIError(code: 69, message: "Hebrew is not installed. Open OpenRamble and download it in Settings → Setup → More languages.")
        }
        return layout.engineDirectory
    }
    let manifest = try ModelManifest.bundled()
    let layout = try ModelInstallLayout(manifest: manifest, root: root)
    let store = ModelStore(manifest: manifest, layout: layout)
    let state = await store.inspectInstalledState()
    if !state.isReady, let equivalentManifest = try ModelManifest.bundledEquivalentCurrent() {
        let equivalentLayout = try ModelInstallLayout(manifest: equivalentManifest, root: root)
        let equivalent = await ModelStore(manifest: equivalentManifest, layout: equivalentLayout).inspectInstalledState()
        if equivalent.isReady {
            return equivalentLayout.engineDirectory
        }
    }
    // The app keeps the model the current one replaced until the new one is
    // ready; the command line uses it in the meantime, exactly as the app does.
    if !state.isReady, let previousManifest = try ModelManifest.bundledPrevious() {
        let previousLayout = try ModelInstallLayout(manifest: previousManifest, root: root)
        let previous = await ModelStore(manifest: previousManifest, layout: previousLayout).inspectInstalledState()
        if ModelLineup(current: state, previous: previous).recognizer == .previous {
            return previousLayout.engineDirectory
        }
    }
    switch state {
    case .ready: return layout.engineDirectory
    case .notInstalled:
        throw CLIError(code: 69, message: "Model is not installed. Open OpenRamble and install it in Settings.")
    case let .repairRequired(reason):
        throw CLIError(code: 69, message: "Model is incomplete or damaged: \(reason). Finish installation or repair it in OpenRamble Settings.")
    default:
        throw CLIError(code: 69, message: "Model is unavailable. Check OpenRamble Settings.")
    }
}

struct Job: Sendable {
    let input: URL
    let output: URL?
}

@MainActor
func run(_ options: Options) async throws -> Int32 {
    if options.help { print(usage); return 0 }
    let directory = try await resolveEngineDirectory(explicit: options.modelDirectory, hebrew: options.hebrew)
    let diarizationDirectory: URL?
    if options.diarize {
        let root = ProcessInfo.processInfo.environment["WAI_MODELS_ROOT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let manifest = try ModelManifest.bundledDiarization()
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        guard await ModelStore(manifest: manifest, layout: layout).inspectInstalledState().isReady else {
            throw CLIError(
                code: 69,
                message: "Speaker identification is not installed yet. Open OpenRamble and finish OpenRamble Voice setup in Settings → Setup."
            )
        }
        diarizationDirectory = layout.engineDirectory
    } else {
        diarizationDirectory = nil
    }
    let savedVoiceprints: [Voiceprint]
    if options.diarize {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            .map { $0.appending(path: "OpenRamble/voiceprints.json") }
        savedVoiceprints = support.map { VoiceprintStore(fileURL: $0).load() } ?? []
    } else {
        savedVoiceprints = []
    }
    let diarizer = options.diarize ? CoreMLSpeakerDiarizer() : nil
    if options.checkModel {
        diagnostic("Model is installed and available.")
        if options.files.isEmpty { return 0 }
    }
    let output = options.outputDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
    if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
    var names: Set<String> = []
    var jobs: [Job] = []
    var failures = 0
    for file in options.files {
        let input = URL(fileURLWithPath: file)
        let stem = input.deletingPathExtension().lastPathComponent
        var name = "\(stem).\(options.format.rawValue)"
        var suffix = 2
        while !names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            name = "\(stem)-\(suffix).\(options.format.rawValue)"
            suffix += 1
        }
        let destination = output?.appending(path: name)
        if let destination, FileManager.default.fileExists(atPath: destination.path) {
            diagnostic("Already exists, left unchanged: \(destination.path)")
            failures += 1
        } else {
            jobs.append(Job(input: input, output: destination))
        }
    }
    guard !jobs.isEmpty else { return 1 }
    let priority = try DictationPriority()
    try await priority.waitForTurn()
    let transcriber = LocalTranscriber()
    do {
        try await transcriber.prepare(modelDirectory: directory)
        let processor = FileTranscriber(transcriber: transcriber, priority: priority)
        try await processor.transcribe(files: jobs.map(\.input), progress: { [count = jobs.count] index, seconds, total in
            diagnostic("Transcribing \(index + 1)/\(count): \(Int(min(100, seconds / max(total, 0.001) * 100)))%")
        }, completed: { @MainActor index, outcome in
            let job = jobs[index]
            do {
                let transcript = try outcome.get()
                var diarization: DiarizationResult?
                var speakerNames: [String: String] = [:]
                if let diarizer, let diarizationDirectory {
                    diagnostic("Identifying speakers…")
                    let result = try await diarizer.diarize(fileURL: job.input, modelDirectory: diarizationDirectory)
                    diarization = result
                    speakerNames = SpeakerClustering.matchVoiceprints(
                        centroids: result.centroids,
                        voiceprints: savedVoiceprints
                    )
                }
                if let destination = job.output {
                    try options.format.write(transcript, to: destination, diarization: diarization, speakerNames: speakerNames)
                    diagnostic("Saved: \(destination.path)")
                } else {
                    try FileHandle.standardOutput.write(
                        contentsOf: options.format.render(transcript, diarization: diarization, speakerNames: speakerNames)
                    )
                }
            } catch {
                failures += 1
                diagnostic("Failed: \(job.input.path): \(error)")
            }
        })
    } catch {
        await transcriber.unload()
        throw error
    }
    await transcriber.unload()
    return failures == 0 ? 0 : 1
}

do {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    signal(SIGPIPE, SIG_IGN)
    if rawArgs.first == "last" {
        let cmd = try parseLastCommand(Array(rawArgs.dropFirst()))
        let code = try runLast(cmd)
        exit(code)
    }
    if rawArgs.first == "search" {
        let cmd = try parseHistoryCommand(["search"] + Array(rawArgs.dropFirst()))
        let code = try runHistory(cmd)
        exit(code)
    }
    if rawArgs.first == "history" {
        let cmd = try parseHistoryCommand(Array(rawArgs.dropFirst()))
        let code = try runHistory(cmd)
        exit(code)
    }
    if rawArgs.first == "listen" {
        let cmd = try parseListenCommand(Array(rawArgs.dropFirst()))
        let work = Task { try await runListen(cmd) }
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { @Sendable in work.cancel() }
            source.resume()
            return source
        }
        do {
            let code = try await work.value
            signals.forEach { $0.cancel() }
            exit(code)
        } catch {
            signals.forEach { $0.cancel() }
            throw error
        }
    }
    if rawArgs.first == "meetings" {
        let cmd = try parseMeetingsCommand(Array(rawArgs.dropFirst()))
        let code = try runMeetings(cmd)
        exit(code)
    }
    if rawArgs.first == "dictionary" {
        let cmd = try parseDictionaryCommand(Array(rawArgs.dropFirst()))
        let code = try runDictionary(cmd)
        exit(code)
    }
    let options = try Options(rawArgs)
    let work = Task { try await run(options) }
    let signals = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { @Sendable in work.cancel() }
        source.resume()
        return source
    }
    do {
        let code = try await work.value
        signals.forEach { $0.cancel() }
        exit(code)
    } catch {
        signals.forEach { $0.cancel() }
        throw error
    }
} catch is CancellationError {
    diagnostic("Interrupted. Completed output files have been kept.")
    exit(130)
} catch let error as CLIError {
    diagnostic(error.message)
    exit(error.code)
} catch {
    diagnostic("Transcription failed: \(error)")
    exit(70)
}
