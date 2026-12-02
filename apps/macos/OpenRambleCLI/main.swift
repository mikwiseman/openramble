import Darwin
import DictationCore
import Foundation
import LocalASR

func diagnostic(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

let usage = """
Usage: openramble AUDIO_FILE [--format txt|json|srt|vtt]
       openramble AUDIO_FILE... --output-dir DIRECTORY [--format FORMAT]
       openramble meetings list [--json] [--limit N]
       openramble meetings get <id|latest> [--format markdown|json|txt]
       openramble --check-model

Uses the installed OpenRamble Voice model offline, even when the GUI is closed.
With --hebrew it uses the optional Hebrew model from Settings → Setup.
The `meetings` subcommand reads your local Library directly from disk, offline.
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
  WAI_MODELS_ROOT         model install root (Application Support by default)
  OPENRAMBLE_SUPPORT_ROOT support folder override for `meetings` subcommand
"""

let meetingsUsage = """
Usage: openramble meetings list [--json] [--limit N]
       openramble meetings get <id|latest> [--format markdown|json|txt]

Reads local OpenRamble recordings directly from Application Support, completely offline.
"""

enum MeetingsCommand: Sendable {
    case help
    case list(json: Bool, limit: Int?)
    case get(query: String, format: MeetingOutputFormat)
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
                throw CLIError(code: 64, message: "Unknown option for meetings list: \(arg)")
            }
        }
        return .list(json: json, limit: limit)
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
    default:
        throw CLIError(code: 64, message: "Unknown meetings subcommand: \(sub)\n\n\(meetingsUsage)")
    }
}

func resolveRecordingsRoot() throws -> URL {
    let base: URL
    if let override = ProcessInfo.processInfo.environment["OPENRAMBLE_SUPPORT_ROOT"], !override.isEmpty {
        base = URL(fileURLWithPath: override, isDirectory: true)
    } else if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        base = appSupport
    } else {
        throw CLIError(code: 70, message: "Could not locate Application Support directory.")
    }
    return base.appending(path: "OpenRamble/Recordings", directoryHint: .isDirectory)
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
    let hasSummary: Bool
    let speakerNames: [String: String]
}

struct CLIMeetingExport: Codable {
    let metadata: MeetingRecordingMetadata
    let utterances: [MeetingUtterance]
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
    case let .list(asJSON, limit):
        let slice = limit.map { Array(meetings.prefix($0)) } ?? meetings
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
                    hasSummary: meta.summary != nil,
                    speakerNames: meta.speakerNames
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
        let target: MeetingRecordingMetadata
        if query.lowercased() == "latest" {
            guard let newest = meetings.first else {
                throw CLIError(code: 66, message: "No recordings found in \(root.path).")
            }
            target = newest
        } else {
            let lowered = query.lowercased()
            let matches = meetings.filter { $0.id.uuidString.lowercased().hasPrefix(lowered) }
            guard let first = matches.first else {
                throw CLIError(code: 66, message: "No recording matches '\(query)'.")
            }
            guard matches.count == 1 else {
                throw CLIError(code: 64, message: "Prefix '\(query)' matches \(matches.count) recordings; pass more characters.")
            }
            target = first
        }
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
    if rawArgs.first == "meetings" {
        let cmd = try parseMeetingsCommand(Array(rawArgs.dropFirst()))
        let code = try runMeetings(cmd)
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
