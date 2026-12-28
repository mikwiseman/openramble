import CryptoKit
import DictationCore
import Foundation
import LocalASR

/// Sends the clips of the check folder the app's own way through the voice
/// cleaner and counts how often the right answer comes out.
///
/// `VoiceCleaners.swift` in this folder is a link to the app's own file: the
/// session that runs here is the one that runs in the app, line for line.
/// Every clip is spoken into it in tenths of a second, as fast as somebody
/// speaks. Then the key goes up, Voice 5.1 reads the plain sound with the Lock,
/// and the session decides.
///
/// `VoiceCleanerCheck` counts, and its marks decide how this ends: 0 when they
/// are all met, 1 when one is missed. No text and no path is ever printed.
///
/// Usage:
///   asr-bench check-cleaner <check-folder> --cleaner <wesep-cleaner-8bit.bin> \
///     [--speaker-dir <dir>] [--model-dir <dir>]
func checkCleaner(_ args: [String]) async -> Never {
    let options = parseCheckCleanerArgs(args)
    let lines: [VoiceCleanerCheck.Expected]
    let data = FileManager.default.contents(atPath: options.folder.appending(path: "expected.jsonl").path) ?? Data()
    // Only the supplied public check may name disagreements, even if another
    // manifest reuses its IDs. No paths or transcript strings leave the tool.
    let publicCheck = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        == "ca555dda9f7b7eafd381b9dfad3c57dce6ffbfa5dc890b245cd0fe665f4e779b"
    do {
        lines = try VoiceCleanerCheck.expected(in: data)
    } catch let VoiceCleanerCheck.Failure.unreadableLine(number) {
        writeStderr("error: line \(number) of expected.jsonl can't be read")
        exit(65)
    } catch let VoiceCleanerCheck.Failure.sameIDTwice(number) {
        writeStderr("error: line \(number) of expected.jsonl has the id of a line before it")
        exit(65)
    } catch {
        writeStderr("error: the check folder has no expected.jsonl with clips in it")
        exit(66)
    }
    guard FileManager.default.isReadableFile(atPath: options.cleaner.path) else {
        writeStderr("error: the cleaner's file is not there")
        exit(66)
    }

    let transcriber = LocalTranscriber()
    let speakerDirectory: URL
    do {
        let engineDirectory = try await resolveSilentEngineDirectory(explicit: options.modelDir)
        speakerDirectory = try await resolveSilentSpeakerDirectory(explicit: options.speakerDir)
        try await transcriber.prepare(modelDirectory: engineDirectory)
    } catch {
        await transcriber.unload()
        writeStderr("error: could not prepare the local models")
        exit(69)
    }
    guard transcriber.hasSpeakerConditioning else {
        await transcriber.unload()
        writeStderr("error: installed ASR model does not support Voice Lock conditioning")
        exit(69)
    }

    let way = VoiceCleanerWay(
        cleaner: OreVoiceCleaner(file: options.cleaner),
        lock: CoreMLSpeakerDiarizer(),
        cleanerDiarizer: CoreMLSpeakerDiarizer(),
        speakerDirectory: speakerDirectory,
        transcriber: transcriber
    )
    var check = VoiceCleanerCheck()
    for line in lines {
        do {
            check.record(line, try await way.measure(line, in: options.folder))
        } catch {
            check.record(line, nil)
        }
        writeStderr("\(check.clips) of \(lines.count), not run: \(check.notRun.count)")
    }

    // Before exit(), as everywhere in this tool: the Metal runtime's teardown
    // aborts the process while a model is still loaded.
    way.cleaner.rest()
    await way.lock.unload()
    await way.cleanerDiarizer.unload()
    await transcriber.unload()
    print(check.formatted(includePublicIDs: publicCheck))
    exit(check.passed ? 0 : 1)
}

/// One clip after the other, wired as `AppState.voiceCleanerSource()` and the
/// recognizer call of `AppState` wire it.
private struct VoiceCleanerWay {
    let cleaner: OreVoiceCleaner
    let lock: CoreMLSpeakerDiarizer
    let cleanerDiarizer: CoreMLSpeakerDiarizer
    let speakerDirectory: URL
    let transcriber: LocalTranscriber
    let reader = AudioFileReader()
    let pipeline = TextPipeline(
        replacements: StarterDictionary.missing(from: []), context: DictationContext(useBuiltInPack: true)
    )

    /// Why a clip says nothing about the cleaner. Never which clip.
    enum NotRun: Error {
        case voice, owner, voiceprint, clip, plain
    }

    func measure(_ line: VoiceCleanerCheck.Expected, in folder: URL) async throws -> VoiceCleanerCheck.Measured {
        guard let voiceURL = VoiceCleanerBatch.checkFile(line.voice, in: folder),
              let voice = VoiceCleanerBatch.loadOwnerSamples(from: voiceURL, reader: reader) else { throw NotRun.voice }
        guard let owner = await cleaner.owner(from: voice.prefix10s) else { throw NotRun.owner }
        guard let voiceprint = await lock.voiceEmbedding(samples: voice.full, modelDirectory: speakerDirectory),
              SpeakerClustering.l2Normalize(voiceprint) != nil else { throw NotRun.voiceprint }
        guard let clipURL = VoiceCleanerBatch.checkFile(line.clip, in: folder),
              let samples = try? reader.samples(from: clipURL), !samples.isEmpty else { throw NotRun.clip }

        // The only lesson is this row's sample. Neither the app's profiles
        // nor any previous row can supply the owner or the voice print.
        let profile = VoiceLockProfile(
            embedding: voiceprint, enrolledSeconds: Double(voice.full.count) / 16_000,
            sampleCount: 1, enrolledDeviceUID: nil
        )
        let prototypes = profile.prototypeEmbeddings
        let diarizer = cleanerDiarizer, speakerDirectory = speakerDirectory, transcriber = transcriber
        let watch = Watch()
        let backing = WatchedCleaner(cleaner, watch)
        let session = VoiceCleanerSession(
            canRead: { transcriber.hasSpeakerConditioning },
            lookUp: { (backing, owner) },
            isOwnerStillValid: { true },
            hearVoice: { sound in
                await diarizer.speakerConditioning(samples: sound, profile: profile, modelDirectory: speakerDirectory)
            },
            scanLikeness: { _, look in
                let likeness = look.likeness(to: prototypes)
                watch.scanned(likeness)
                return likeness
            },
            readCleaned: { sound, conditioning, shouldYield in
                try await transcriber.transcribeTimed(
                    samples: sound, speakerConditioning: conditioning, marks: true, shouldYield: shouldYield
                )
            }
        )

        // The person speaks.
        let piece = 1_600
        let began = ContinuousClock.now
        for start in stride(from: 0, to: samples.count, by: piece) {
            let end = min(start + piece, samples.count)
            try await Task.sleep(until: began.advanced(by: .seconds(Double(end) / 16_000)), clock: .continuous)
            session.hear(Array(samples[start..<end]))
        }

        // The key goes up.
        let keyUp = ContinuousClock.now
        session.takeIsOver(samples, isReadWhole: true)
        watch.keyIsUp()
        guard let conditioning = await lock.speakerConditioning(
                  samples: samples, profile: profile, modelDirectory: speakerDirectory
              ),
              let plain = try? await transcriber.transcribeTimed(
                  samples: QuietTake().raised(samples), speakerConditioning: conditioning,
                  marks: true, shouldYield: { false }
              ), plain.usedSpeakerConditioning else {
            session.cancel()
            throw NotRun.plain
        }
        let choice = await DictationController.finishCleaner(
            session, after: keyUp, plainSamples: samples, plainResult: plain, pipeline: pipeline
        )
        let cleaned = choice.cleaned?.reading
        // When the take needs no cleaning the app never asks for likeness.
        // Measure the plain likeness only now, outside the decision's budget.
        var plainLikeness = watch.plainLikeness
        if plainLikeness == nil {
            plainLikeness = await lock.cleanerLikeness(
                samples: samples, againstPrototypes: prototypes, modelDirectory: speakerDirectory
            )
        }

        return VoiceCleanerCheck.Measured(
            used: cleaned == nil ? .plain : .cleaned,
            text: cleaned?.result.text ?? plain.text,
            share: VoiceCleaning.summarize(marks: conditioning.fddt).otherVoiceShare,
            plainLikeness: plainLikeness,
            cleanedLikeness: watch.cleanedLikeness,
            beganLive: watch.beganLive,
            tooLate: choice.timedOut
        )
    }
}

/// What the session keeps to itself and the check needs to know.
private final class Watch: @unchecked Sendable {
    private let lock = NSLock()
    private var scans: [Float?] = []
    private var isKeyUp = false
    private var live = false

    // The session scans plain first, then cleaned, even for identical samples.
    func scanned(_ value: Float?) { lock.withLock { scans.append(value) } }
    var plainLikeness: Float? { lock.withLock { scans.first ?? nil } }
    var cleanedLikeness: Float? { lock.withLock { scans.count == 2 ? scans[1] : nil } }
    var beganLive: Bool { lock.withLock { live } }
    func keyIsUp() { lock.withLock { isKeyUp = true } }
    func cleaningBegins() { lock.withLock { if !isKeyUp { live = true } } }
}

/// The app's cleaner, and a note of when the session asked for it.
private final class WatchedCleaner: VoiceCleanerBacking {
    private let cleaner: OreVoiceCleaner
    private let watch: Watch
    var file: URL { cleaner.file }

    init(_ cleaner: OreVoiceCleaner, _ watch: Watch) {
        self.cleaner = cleaner
        self.watch = watch
    }

    func owner(from samples: [Float]) async -> [Float]? { await cleaner.owner(from: samples) }
    func rest() { cleaner.rest() }
    func startStreamingTake(
        owner: [Float], pieceSeconds: Float, afterSeconds: Float, threads: Int
    ) -> (any VoiceCleanerTakeBacking)? {
        watch.cleaningBegins()
        return cleaner.startStreamingTake(
            owner: owner, pieceSeconds: pieceSeconds, afterSeconds: afterSeconds, threads: threads
        )
    }
}

private struct CheckCleanerOptions {
    let folder: URL
    let cleaner: URL
    let speakerDir: URL?
    let modelDir: URL?
}

private func parseCheckCleanerArgs(_ args: [String]) -> CheckCleanerOptions {
    func refuse() -> Never {
        writeStderr("usage: asr-bench check-cleaner <check-folder> --cleaner <bin> [--speaker-dir <dir>] [--model-dir <dir>]")
        exit(64)
    }
    var folder: URL?, cleaner: URL?, speakerDir: URL?, modelDir: URL?
    var rest = args[...]
    while let arg = rest.popFirst() {
        switch arg {
        case "--cleaner", "--speaker-dir", "--model-dir":
            guard let value = rest.popFirst() else { refuse() }
            let url = URL(fileURLWithPath: value, isDirectory: arg != "--cleaner")
            if arg == "--cleaner" { cleaner = url } else if arg == "--speaker-dir" { speakerDir = url } else { modelDir = url }
        default:
            guard !arg.hasPrefix("--"), folder == nil else { refuse() }
            folder = URL(fileURLWithPath: arg, isDirectory: true)
        }
    }
    guard let folder, let cleaner else { refuse() }
    return CheckCleanerOptions(folder: folder, cleaner: cleaner, speakerDir: speakerDir, modelDir: modelDir)
}
