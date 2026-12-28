import DictationCore
import Foundation
import LocalASR

/// Numbers-only batch audit of the voice cleaner over local audio recordings.
///
/// Prints ONLY integer counts — never a word from any transcript and never a
/// file name or path. Runs the exact same cleaning, levelling, marks/likeness,
/// Voice 5.1 + Lock, and `VoiceCleaning` decision path as the Mac app.
///
/// Usage:
///   asr-bench count-cleaner \
///     --owner <owner-sample.wav> \
///     --cleaner <wesep-cleaner-8bit.bin> \
///     [--speaker-dir <dir>] [--model-dir <dir>] \
///     <file-or-dir>...
///
/// Or with an existing Mac support folder (reading `voice-lock-profile.json`
/// and `voice-cleaner-owner.json`, defaulting inputs to `<support-dir>/History`):
///   asr-bench count-cleaner \
///     --support-dir <dir> \
///     [--cleaner <wesep-cleaner-8bit.bin>] \
///     [--speaker-dir <dir>] [--model-dir <dir>] \
///     [<file-or-dir>...]
func countCleaner(_ args: [String]) async throws {
    let options = try parseCountCleanerArgs(args)

    let engineDirectory = try await resolveSilentEngineDirectory(explicit: options.modelDir)
    let speakerDirectory = try await resolveSilentSpeakerDirectory(explicit: options.speakerDir)
    let cleanerFile = try resolveSilentCleanerFile(explicit: options.cleanerFile)

    let cleaner = OreVoiceCleaner(file: cleanerFile)
    let diarizer = CoreMLSpeakerDiarizer()
    let reader = AudioFileReader()

    let (owner192, centroid256, prototypes256) = await loadOwnerReference(
        options: options,
        cleaner: cleaner,
        diarizer: diarizer,
        speakerDirectory: speakerDirectory,
        reader: reader
    )

    let recordings = VoiceCleanerBatch.collectAudioFiles(
        from: options.inputs,
        excluding: options.ownerFile
    )

    let transcriber = LocalTranscriber()
    try await transcriber.prepare(modelDirectory: engineDirectory)
    defer {
        cleaner.rest()
    }

    guard transcriber.hasSpeakerConditioning else {
        await transcriber.unload()
        writeStderr("error: installed ASR model does not support Voice Lock conditioning")
        exit(69)
    }

    let chunkSize = 1_600 // 0.1 s pieces, matching streaming dictation tests.
    let counts = await VoiceCleanerBatch.count(
        files: recordings,
        readSamples: { file in try? reader.samples(from: file) },
        buildMarks: { samples in
            await diarizer.voiceFDDT(
                samples: samples,
                againstPrototypes: prototypes256,
                modelDirectory: speakerDirectory
            )
        },
        scanLikeness: { samples in
            await diarizer.cleanerLikeness(
                samples: samples,
                againstPrototypes: prototypes256,
                modelDirectory: speakerDirectory
            )
        },
        clean: { plainSamples in
            guard let take = cleaner.beginTake(
                owner: owner192,
                pieceSeconds: 2,
                afterSeconds: 1,
                threads: 2
            ) else {
                return nil
            }
            var cursor = 0
            while cursor < plainSamples.count {
                let end = min(cursor + chunkSize, plainSamples.count)
                take.hear(Array(plainSamples[cursor..<end]))
                cursor = end
            }
            return await take.finish()
        },
        transcribe: { levelled, marks in
            guard let conditioning = SpeakerConditioning(ownerEmbedding: centroid256, fddt: marks) else {
                return nil
            }
            return (try? await transcriber.transcribeTimed(
                samples: levelled,
                speakerConditioning: conditioning,
                marks: true,
                shouldYield: { false }
            ))?.text
        }
    )

    await transcriber.unload()
    await diarizer.unload()
    print(counts.formatted())
}

// MARK: - Option parsing & silent asset resolution

private struct CountCleanerOptions {
    var ownerFile: URL?
    var supportDir: URL?
    var cleanerFile: URL?
    var speakerDir: URL?
    var modelDir: URL?
    var inputs: [URL] = []
}

func writeStderr(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func parseCountCleanerArgs(_ args: [String]) throws -> CountCleanerOptions {
    var options = CountCleanerOptions()
    var i = 0
    func nextValue(_ flag: String) -> String {
        guard i + 1 < args.count else {
            writeStderr("error: missing value for \(flag)")
            exit(64)
        }
        i += 1
        return args[i]
    }
    while i < args.count {
        switch args[i] {
        case "--owner":
            options.ownerFile = URL(fileURLWithPath: nextValue("--owner"))
        case "--support-dir":
            options.supportDir = URL(fileURLWithPath: nextValue("--support-dir"), isDirectory: true)
        case "--cleaner":
            options.cleanerFile = URL(fileURLWithPath: nextValue("--cleaner"))
        case "--speaker-dir":
            options.speakerDir = URL(fileURLWithPath: nextValue("--speaker-dir"), isDirectory: true)
        case "--model-dir":
            options.modelDir = URL(fileURLWithPath: nextValue("--model-dir"), isDirectory: true)
        case "--help", "-h":
            writeStderr("usage: asr-bench count-cleaner (--owner <wav> | --support-dir <dir>) [--cleaner <bin>] [--speaker-dir <dir>] [--model-dir <dir>] [<file-or-dir>...]")
            exit(0)
        default:
            if args[i].hasPrefix("--") {
                writeStderr("error: unknown option")
                exit(64)
            }
            options.inputs.append(URL(fileURLWithPath: args[i]))
        }
        i += 1
    }
    if options.inputs.isEmpty, let supportDir = options.supportDir {
        options.inputs = [supportDir.appending(path: "History", directoryHint: .isDirectory)]
    }
    guard options.ownerFile != nil || options.supportDir != nil else {
        writeStderr("error: pass --owner <sample.wav> or --support-dir <dir>")
        exit(64)
    }
    guard !options.inputs.isEmpty else {
        writeStderr("error: pass at least one audio file or directory")
        exit(64)
    }
    return options
}

func resolveSilentEngineDirectory(explicit: URL?) async throws -> URL {
    if let explicit { return explicit }
    if let envPath = ProcessInfo.processInfo.environment["WAI_ASR_MODEL_DIR"] {
        return URL(fileURLWithPath: envPath, isDirectory: true)
    }
    let (store, layout, _) = try makeStore()
    guard await store.inspectInstalledState().isReady else {
        writeStderr("error: ASR model is not installed")
        exit(69)
    }
    return layout.engineDirectory
}

func resolveSilentSpeakerDirectory(explicit: URL?) async throws -> URL {
    if let explicit { return explicit }
    let manifest = try ModelManifest.bundledDiarization()
    let layout = try ModelInstallLayout(manifest: manifest, root: modelsRoot())
    let store = ModelStore(manifest: manifest, layout: layout)
    guard await store.inspectInstalledState().isReady else {
        writeStderr("error: speaker model is not installed")
        exit(69)
    }
    return layout.engineDirectory
}

private func resolveSilentCleanerFile(explicit: URL?) throws -> URL {
    if let explicit { return explicit }
    let manifest = try ModelManifest.bundled()
    let layout = try ModelInstallLayout(manifest: manifest, root: modelsRoot())
    guard let found = OreVoiceCleaner.file(inModels: layout.root) else {
        writeStderr("error: voice cleaner file is not present")
        exit(69)
    }
    return found
}

private func loadOwnerReference(
    options: CountCleanerOptions,
    cleaner: OreVoiceCleaner,
    diarizer: CoreMLSpeakerDiarizer,
    speakerDirectory: URL,
    reader: AudioFileReader
) async -> (owner192: [Float], centroid256: [Float], prototypes256: [[Float]]) {
    if let ownerURL = options.ownerFile {
        guard let loaded = VoiceCleanerBatch.loadOwnerSamples(from: ownerURL, reader: reader),
              let owner192 = await cleaner.owner(from: loaded.prefix10s),
              let emb = await diarizer.voiceEmbedding(samples: loaded.full, modelDirectory: speakerDirectory),
              let centroid = SpeakerClustering.l2Normalize(emb) else {
            writeStderr("error: could not compute owner voice reference")
            exit(65)
        }
        return (owner192, centroid, [centroid])
    }

    guard let supportDir = options.supportDir else {
        writeStderr("error: missing owner voice reference")
        exit(64)
    }
    let profiles = VoiceLockProfileStore(
        fileURL: supportDir.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
    ).loadAll()
    guard let owner = VoiceCleanerOwnerStore(
        fileURL: supportDir.appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
    ).load(), let profile = owner.profile(in: profiles),
          let centroid = SpeakerClustering.l2Normalize(profile.embedding) else {
        writeStderr("error: no matching voice lock profile and cleaner owner")
        exit(65)
    }
    return (owner.embedding, centroid, profile.prototypeEmbeddings)
}
