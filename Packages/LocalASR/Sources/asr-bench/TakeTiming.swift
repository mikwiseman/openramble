import DictationCore
import Foundation
import LocalASR
import NaturalLanguage

/// How long a person waits between letting go of the key and the text, with
/// the voice cleaner and the second recognizer, on the app's own path.
///
/// The app's `DictationController` runs here with the real models, wired as
/// `AppState` wires them. Only the microphone and the window are stand-ins: a
/// recording is given to the take in tenths of a second, as fast as somebody
/// speaks, because much is read meanwhile, and it is cut at its pauses as the
/// microphone cuts it.
///
/// Prints times and counts, and when each step ran after the key. No text and
/// no path.
///
/// Usage:
///   asr-bench time-take <clip.wav>… --voice <lesson.wav> --cleaner <bin> (--helper <gguf> | --leader <gguf>)
///     [--seconds 5,10,20] [--ways today,lock,helper,cleaner,both] [--runs 11]
///     [--ends whole] [--stream-long] [--mics one,live,whole,aimed] [--whisper <lesson.wav>] [--speaker-dir <dir>] [--model-dir <dir>]
///
/// A take ends in the middle of a word as often as not, so each run leaves out
/// a little more of the end. `--ends whole` leaves it out at the beginning, for
/// a take whose last pause is what is timed. `--door loudest,nearer,early` has
/// the English helper listen for the person by each of these rules in turn.
///
/// `today` is the Lock without looking at the voice while the key is held.
/// `--helper` is the English second recognizer. `--leader` is the Russian one,
/// with its lesson beside it: it leads (`LeadingEar`), and with the cleaner it
/// reads the half cleaned take. `--whisper` is the person's whispered lesson, for
/// clips that are whispered; `whispered` counts the takes that Ramble took for one.
/// With `--each` every clip is a take of its own, from its beginning to its end.
///
/// `--mics live` gives the take to the three microphones of a MacBook, joined
/// while the person speaks: three copies of the recording, a little apart. The
/// joiner asks Voice Lock for marks on its way, and its last 96 ms come after the
/// key. With `one,live` both take turns, and the wait of every take is printed.
/// `--mics aimed` aims them at the person as the app does with "aims at me": a take of
/// half a minute at most once the key is up, a longer one piece by piece on its way.
/// `whole` is 0.74's way, in which a longer one is the first microphone's. Three copies
/// again, so the sound stays about the same and only the time counts.
@MainActor
func timeTake(_ args: [String]) async -> Never {
    let options = parseTakeTimingArgs(args)
    let reader = AudioFileReader()
    var sound: [Float] = [], each: [[Float]] = []
    for clip in options.clips {
        guard let samples = try? reader.samples(from: clip) else { stopTiming("a clip can't be read", 66) }
        sound += samples
        each.append(samples)
    }
    guard let voice = VoiceCleanerBatch.loadOwnerSamples(from: options.voice, reader: reader) else {
        stopTiming("the lesson can't be read", 66)
    }

    let transcriber = LocalTranscriber(), lock = CoreMLSpeakerDiarizer(), cleanerLock = CoreMLSpeakerDiarizer()
    let cleaner = OreVoiceCleaner(file: options.cleaner), helper = options.helper.map { CohereSecondEar(file: $0) }
    let russian = options.leader.map { OreSecondEar(file: $0) }, leader = russian.map { OreLeadingEar($0) }
    if let leader, !leader.isHere { stopTiming("the leader has no lesson beside it", 66) }
    let speakerDirectory: URL
    do {
        let engineDirectory = try await resolveSilentEngineDirectory(explicit: options.modelDir)
        speakerDirectory = try await resolveSilentSpeakerDirectory(explicit: options.speakerDir)
        try await transcriber.prepare(modelDirectory: engineDirectory)
    } catch {
        stopTiming("could not prepare the local models", 69)
    }
    let cleans = options.ways.contains(where: \.hasCleaner)
    let owner = cleans ? await cleaner.owner(from: voice.prefix10s) : nil
    guard transcriber.hasSpeakerConditioning, !cleans || owner != nil,
          let voiceprint = await lock.voiceEmbedding(samples: voice.full, modelDirectory: speakerDirectory)
    else { stopTiming("no Voice Lock or no cleaner", 69) }
    let spoken = VoiceLockProfile(
        embedding: voiceprint, enrolledSeconds: Double(voice.full.count) / 16_000, sampleCount: 1, enrolledDeviceUID: nil
    )
    var both = spoken
    if let file = options.whisper {
        guard let low = try? reader.samples(from: file),
              let mark = await lock.voiceEmbedding(samples: low, modelDirectory: speakerDirectory)
                  .flatMap(SpeakerClustering.l2Normalize) else { stopTiming("the whispered lesson can't be read", 66) }
        both = spoken.withMark(VoiceLockPrototype(
            slot: .whispered, embedding: mark, voicedSeconds: Double(low.count) / 16_000,
            rmsDBFS: VoiceLockGate.analyzeAudio(samples: low).rmsDBFS, immutable: false
        ))
        guard both.hasWhisperedMark else { stopTiming("the whispered mark was not taken", 66) }
    }
    let profile = both, whispers = profile.hasWhisperedMark
    await transcriber.setReportsCertainty(true)

    let say: @Sendable ([Float], SpeakerConditioning?, @escaping @Sendable () -> Bool) async throws -> ASRResult = {
        try await transcriber.transcribeTimed(samples: $0, speakerConditioning: $1, marks: true, shouldYield: $2)
    }
    let keeper = options.mics.contains(where: \.aims) ? OreKeeper.openBundled() : nil
    if options.mics.contains(where: \.aims), keeper == nil { stopTiming("no network that aims", 69) }
    // As `AppState` keeps what Voice Lock found in the stretch just read.
    let takeVoice = TakeVoice()
    func take(
        _ samples: [Float], _ way: TakeTimingWay, _ door: LeadingEnglishSource.Door, _ mics: TakeTimingMics = .one
    ) async -> TakeTimingRun? {
        // The same sound comes every time and must be looked at every time.
        takeVoice.want(false)
        takeVoice.want(true)
        let inserter = HeldText(), steps = TakeTimingSteps()
        let joined = mics != .live ? nil : PlayedMicrophones(samples) { samples in
            await steps.timed("joiner's voice") {
                await lock.speakerConditioning(samples: samples, profile: profile, modelDirectory: speakerDirectory)
            }?.fddt
        }
        if mics == .live, joined == nil { return nil }
        let aim = mics.aims ? keeper.map { PlayedAim(keeper: $0, inPieces: mics == .aimed) } : nil
        if mics.aims, aim == nil { return nil }
        let capture = PlayedCapture(samples, joined, aim) { aim in await steps.timed("aimed") { aim() } }
        let quiet = QuietTake()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let known = await takeVoice.look(at: samples, for: profile) {
                    await steps.timed("voice") {
                        await lock.speakerConditioning(
                            samples: samples, profile: profile, modelDirectory: speakerDirectory
                        )
                    }
                }
                takeVoice.keep(known, for: samples)
                let asked = FirstListen.current
                let first = asked.map { asked in
                    FirstListen(isSameSound: asked.isSameSound, heard: {
                        steps.now("first words")
                        asked.heard($0)
                    }, isEnough: asked.isEnough, hasLooked: {
                        steps.now("looked")
                        asked.hasLooked()
                    })
                }
                return try await steps.timed("words") {
                    try await FirstListen.$current.withValue(first) {
                        try await say(quiet.raised(samples), known, { false })
                    }
                }
            },
            inserter: inserter,
            overlay: NoOverlay(),
            sounds: NoSounds(),
            pipeline: { _ in
                TextPipeline(
                    replacements: StarterDictionary.missing(from: []), context: DictationContext(useBuiltInPack: true)
                )
            },
            hasSpeechAfter: { try await transcriber.hasSpeechAfter(cutSample: $0, in: $1) },
            scoreSpan: { transcriber.scoreSpanSynchronously($0, startMs: $1, endMs: $2) }
        )
        var run = TakeTimingRun(), landed: ContinuousClock.Instant?
        controller.streamsUnbrokenTakes = options.streamLong
        controller.onTakeReachesRecognizer = { quiet.begin() }
        controller.onLiveAudioSamples = { transcriber.feedLiveAudioImmediately($0) }
        if way != .today { controller.soundFollower = { VoiceAhead(lock, modelDirectory: speakerDirectory) } }
        controller.onTextInserted = { _ in landed = .now }
        controller.onSecondEar = {
            (run.helperAnswered, run.helperWaited, run.helperWrote) = ($0.answered, $0.waited, $0.led != nil)
        }
        controller.onVoiceCleaner = { run.usedCleaned = $0.usedCleaned; run.ranOut = $0.timedOut; run.cleanerWaited = $0.waited }
        // As `AppState` asks for the voice of a take it may know already.
        @Sendable func voice(in samples: [Float]) async -> LeadingEarSource.Voice? {
            if let known = takeVoice.voice(for: samples) { return known }
            let found = await takeVoice.look(at: samples, for: profile) {
                await steps.timed("whole voice") {
                    await lock.speakerConditioning(samples: samples, profile: profile, modelDirectory: speakerDirectory)
                }
            }
            return found.map(LeadingEarSource.Voice.init)
        }
        // As in the app: a gap between two languages is read again, and a take in which only
        // others talk is looked for. Nobody is as soft as asked for here, so that this
        // costs its time and leaves out nothing.
        controller.findsLostWords = true
        controller.voiceMarksForLostWords = { await voice(in: $0) }
        controller.takeMicrophone = { "played" }
        controller.voiceSampleDate = { _ in .distantPast }
        controller.inputLevel = { 0 }
        controller.ownLoudness = { _, _ in -200 }
        if whispers {
            controller.whisperVoice = { await voice(in: $0) }
            controller.transcribeOrdinarySamples = { samples in
                let known = await steps.timed("spoken voice") {
                    await lock.spokenSpeakerConditioning(samples: samples, profile: profile, modelDirectory: speakerDirectory)
                }
                return try await steps.timed("ordinary words") { try await say(quiet.raised(samples), known, { false }) }
            }
        }
        @Sendable func conditioning(for person: LeadingEnglishSource.Person?) async -> SpeakerConditioning? {
            switch person {
            case nil: nil
            case .known(let voice): SpeakerConditioning(voice)
            case .unseen(let mark): await lock.unseen(profile, mark: mark, modelDirectory: speakerDirectory)
            }
        }
        if way.hasHelper, let russian, let leader {
            controller.secondEar = {
                var source = SecondEarSource(taught: [], readers: [.russian: { samples, _ in
                    await steps.timed("helper") { await russian.read(samples) }
                }], isEnglish: isEnglish)
                source.leading = LeadingEarSource(voice: { await voice(in: $0) }) { samples, pieces, known in
                    await steps.timed("helper leads") { await leader.read(samples, pieces: pieces, voice: known) }
                }
                if whispers { source.whisperVoice = { await voice(in: $0) } }
                return source
            }
            russian.prepare()
            leader.prepare()
        }
        if way.hasHelper, let helper {
            // As after an English take: every one here is.
            controller.expectsEnglish = true
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [],
                    readers: [.english: { samples, first in
                        await steps.timed("helper") { await helper.read(samples, knowing: first) }
                    }],
                    isEnglish: isEnglish
                )
                let known: LeadingEarSource.Listener = { await voice(in: $0) }
                source.leadingEnglish = LeadingEnglishSource(
                    voice: helper.hearsVoices ? known : nil,
                    hearAhead: { samples, person in
                        let whom = await conditioning(for: person)
                        await steps.timed(whom == nil ? "helper hears" : "helper hears him") {
                            await helper.hearAhead(samples, speakerConditioning: whom)
                        }
                    },
                    read: { samples, first, person in
                        let whom = await conditioning(for: person)
                        let text = await steps.timed(whom == nil ? "helper writes" : "helper writes him") {
                            await helper.read(samples, knowing: first, clean: true, speakerConditioning: whom)
                        }
                        if whom != nil, Task.isCancelled { steps.now(TakeTimingRun.late) }
                        return text
                    }
                )
                source.leadingEnglish?.door = door
                if whispers { source.whisperVoice = { await voice(in: $0) } }
                return source
            }
            helper.prepare()
        }
        let hearHalfCleaned: @Sendable ([Float]) async -> SpeakerConditioning? = { samples in
            await takeVoice.look(at: samples, for: profile) {
                await steps.timed("half's voice") {
                    await lock.speakerConditioning(samples: samples, profile: profile, modelDirectory: speakerDirectory)
                }
            }
        }
        if way.hasCleaner {
            controller.voiceCleaner = {
                VoiceCleanerSource {
                    VoiceCleanerSession(
                        canRead: { transcriber.hasSpeakerConditioning },
                        lookUp: { owner.map { (cleaner, $0) } },
                        isOwnerStillValid: { true },
                        hearTake: { samples, isReadWhole in
                            await takeVoice.look(at: samples, for: profile) {
                                await steps.timed(isReadWhole ? "voice" : "whole voice") {
                                    await (isReadWhole ? lock : cleanerLock).speakerConditioning(
                                        samples: samples, profile: profile, modelDirectory: speakerDirectory
                                    )
                                }
                            }
                        },
                        hearVoice: { samples in
                            await steps.timed("cleaner's voice") {
                                await cleanerLock.speakerConditioning(
                                    samples: samples, profile: profile, modelDirectory: speakerDirectory
                                )
                            }
                        },
                        heardMarks: { joined?.know($0) },
                        hearHalfCleaned: hearHalfCleaned,
                        looksAhead: !(way.hasHelper && helper != nil),
                        followVoice: { samples, goesOn in
                            if let samples {
                                await cleanerLock.workAhead(
                                    samples: samples, modelDirectory: speakerDirectory, while: goesOn
                                )
                            } else {
                                await cleanerLock.forgetSoundAhead()
                            }
                        },
                        scanLikeness: { $1.likeness(to: profile.prototypeEmbeddings) },
                        readCleaned: { samples, known, stop in
                            try await steps.timed("cleaned words") { try await say(samples, known, stop) }
                        },
                        levelSamples: { samples in
                            // First for the half cleaned take, as soon as it is there.
                            steps.now("levelled")
                            return LocalTranscriber.levelled(samples)
                        }
                    )
                }
            }
        }
        transcriber.resetLiveAudioImmediately()
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await capture.ended()
        let released = ContinuousClock.now
        controller.stop()
        while controller.state != .idle { try? await Task.sleep(for: .milliseconds(1)) }
        guard let landed else { return nil }
        run.wait = released.duration(to: landed)
        run.words = await inserter.words
        run.steps = steps.since(released)
        if whispers, let voice = await voice(in: samples) {
            run.isWhispered = WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive
        }
        run.before = steps.work(before: released, of: ["helper", "helper hears", "helper writes", "helper hears him", "helper writes him"])
        return run
    }

    // The first take of each way opens files and warms the graphics processor.
    for way in options.ways { _ = await take(Array(sound.prefix(5 * 16_000)), way, options.doors[0]) }
    print("waits after the key in milliseconds: best, middle, worst of \(options.runs)")
    let takes = options.takesEach ? each.map { ($0.count / 16_000, $0) }
        : options.seconds.map { ($0, Array(sound.prefix($0 * 16_000))) }
    for (seconds, samples) in takes {
        guard samples.count >= seconds * 16_000 else { stopTiming("the clips are shorter than \(seconds) s", 65) }
        // One after the other in turn, so that a busy minute hits them all.
        var runs: [String: [TakeTimingRun]] = [:]
        // The rules differ only where the helper writes.
        let turns = options.ways.flatMap { way in
            (way.hasHelper ? options.doors : Array(options.doors.prefix(1))).flatMap { door in
                let name = way.hasHelper && options.doors.count > 1 ? "\(way.rawValue) \(door.rawValue)" : way.rawValue
                return options.mics.map { mics in
                    (way, door, mics, name: options.mics.count > 1 ? "\(name) \(mics.rawValue)" : name)
                }
            }
        }
        for run in 0..<options.runs {
            // A take ends anywhere, not always where a piece of it does.
            let less = run % 5 * 6_400
            let samples = options.endsWhole ? Array(samples.dropFirst(less)) : Array(samples.dropLast(less))
            for (way, door, mics, name) in run.isMultiple(of: 2) ? turns : turns.reversed() {
                if let run = await take(samples, way, door, mics) { runs[name, default: []].append(run) }
            }
        }
        for (_, _, _, name) in turns {
            let done = runs[name] ?? []
            func middle(_ of: (TakeTimingRun) -> Duration?) -> Int {
                let all = done.compactMap(of).sorted()
                return all.isEmpty ? 0 : all[all.count / 2].milliseconds
            }
            let waits = done.map(\.wait).sorted()
            guard let best = waits.first, let worst = waits.last else { print("\(seconds) s \(name): no text"); continue }
            print(
                "\(seconds) s \(name): \(best.milliseconds) \(waits[waits.count / 2].milliseconds) \(worst.milliseconds)",
                "| cleaner waited \(middle(\.cleanerWaited)), used \(done.count(where: \.usedCleaned)), ran out \(done.count(where: \.ranOut))",
                "| helper waited \(middle(\.helperWaited)), answered \(done.count(where: \.helperAnswered)), wrote \(done.count(where: \.helperWrote))",
                "| read both ways after the key \(done.count(where: \.hasReadTwice)), too late \(done.count(where: \.wasLate))",
                "| before the key it read \(done.map(\.before.times).sorted()[done.count / 2]) times, \(middle(\.before.took)) ms",
                "| words \(Set(done.map(\.words)).sorted()), takes \(done.count)"
                    + (whispers ? ", whispered \(done.count(where: \.isWhispered))" : "")
            )
            if options.mics.count > 1 { print("     each:", done.map { String($0.wait.milliseconds) }.joined(separator: " ")) }
            // Of one take in the middle and of the slowest, so that the steps add up.
            let ordered = done.sorted { $0.wait < $1.wait }
            for (which, run) in [("middle", ordered[ordered.count / 2]), ("worst", ordered[ordered.count - 1])] {
                print("     \(which): " + run.steps.map { "\($0.name) \($0.began)-\($0.ended)" }.joined(separator: ", "))
            }
        }
    }
    // Before exit(), as everywhere in this tool.
    cleaner.rest()
    helper?.rest()
    russian?.rest()
    await lock.unload()
    await cleanerLock.unload()
    await transcriber.unload()
    exit(0)
}

private enum TakeTimingWay: String {
    case today, lock, helper, cleaner, both
    var hasHelper: Bool { self == .helper || self == .both }
    var hasCleaner: Bool { self == .cleaner || self == .both }
}

private enum TakeTimingMics: String {
    case one, live, whole, aimed
    var aims: Bool { self == .whole || self == .aimed }
}

private struct TakeTimingRun {
    var wait = Duration.zero
    var words = 0
    var usedCleaned = false, ranOut = false, helperAnswered = false, helperWrote = false, isWhispered = false
    var cleanerWaited: Duration?, helperWaited: Duration?
    var steps: [(name: String, began: Int, ended: Int)] = []
    var before: (times: Int, took: Duration) = (0, .zero)
    static let late = "too late"
    var hasReadTwice: Bool { steps.contains { $0.name == "helper writes" } && steps.contains { $0.name == "helper writes him" } }
    var wasLate: Bool { steps.contains { $0.name == Self.late } }
}

/// When each step of a take ran.
private final class TakeTimingSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(name: String, began: ContinuousClock.Instant, ended: ContinuousClock.Instant)] = []

    func timed<T: Sendable>(_ name: String, _ work: @Sendable () async throws -> T) async rethrows -> T {
        let began = ContinuousClock.now
        defer { lock.withLock { all.append((name, began, .now)) } }
        return try await work()
    }

    func now(_ name: String) {
        let now = ContinuousClock.now
        lock.withLock { all.append((name, now, now)) }
    }

    /// How often `names` were begun while the key was held, and how long that took.
    func work(before released: ContinuousClock.Instant, of names: Set<String>) -> (times: Int, took: Duration) {
        let work = lock.withLock { all }.filter { names.contains($0.name) && $0.began < released }
        return (work.count, work.reduce(.zero) { $0 + $1.began.duration(to: $1.ended) })
    }

    /// Those that ended after the key was let go, in milliseconds since then.
    func since(_ released: ContinuousClock.Instant) -> [(name: String, began: Int, ended: Int)] {
        lock.withLock { all }.filter { $0.ended > released }.sorted { $0.began < $1.began }
            .map { ($0.name, released.duration(to: $0.began).milliseconds, released.duration(to: $0.ended).milliseconds) }
    }
}

/// As the app tells it (`SecondEars.isEnglish`).
private func isEnglish(_ text: String) -> Bool {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    return (recognizer.languageHypotheses(withMaximum: 1)[.english] ?? 0) >= 0.8
}

private extension Duration {
    var milliseconds: Int { Int((self / .milliseconds(1)).rounded()) }
}

/// The three microphones of a MacBook, joined while the person speaks (`RecordingLiveThreeMicState`).
private final class PlayedMicrophones: @unchecked Sendable {
    private let raw: [[Float]]
    private let voices: @Sendable ([Float]) async -> [Float]?
    private let lock = NSLock()
    private var stream: ThreeMicLiveStream
    private var question: Task<Void, Never>?

    init?(_ samples: [Float], voices: @escaping @Sendable ([Float]) async -> [Float]?) {
        guard let session = OreThreeMicProvider(isEnabled: { true }).openLiveSession(sampleRate: 48_000, channels: 3) else {
            return nil
        }
        (stream, self.voices) = (ThreeMicLiveStream(session: session), voices)
        var noise: UInt64 = 7
        raw = [0, 8, 17].map { late in
            (0..<samples.count * 3).map { place in
                let at = max(0, place - late), here = samples[at / 3], next = samples[min(at / 3 + 1, samples.count - 1)]
                noise = noise &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let hiss = (Float(noise >> 40) / Float(1 << 24) - 0.5) * 0.000_02
                return (here + (next - here) * Float(at % 3) / 3) / ThreeMicSettings.rawGain + hiss
            }
        }
    }

    /// What comes out for these samples of the recording.
    func hear(_ place: Range<Int>) -> [Float] {
        let part = raw.map { Array($0[place.lowerBound * 3..<place.upperBound * 3]) }
        return lock.withLock {
            guard case let .samples(joined) = stream.processPlanar(part, sampleRate: 48_000) else { return [] }
            if let asked = stream.nextMarkRequest() {
                question = Task.detached(priority: .utility) { [weak self, voices] in
                    let rows = await voices(asked.samples)
                    guard !Task.isCancelled, let self else { return }
                    self.lock.withLock { _ = self.stream.completeMarkRequest(baseStep: asked.baseStep, marks: rows.map { ThreeMicMarks(rows: $0) }) }
                }
            }
            return joined
        }
    }

    func know(_ marks: [Float]) {
        lock.withLock { _ = stream.pushExternalFDDT(firstStep: 0, fddt: marks) }
    }

    /// The last 96 ms, after the key.
    func end() -> [Float] {
        lock.withLock {
            question?.cancel()
            return stream.flushForTakeEnd()
        }
    }
}

/// Three copies of the take, aimed as `RecordingSegmentAttachment` and
/// `RecordingThreeMicState` do it.
private struct PlayedAim: Sendable {
    let keeper: OreKeeper
    let inPieces: Bool
    private var pieces = AimedPieces()
    private var places = AimedPieces.places
    private var joined = 0

    init(keeper: OreKeeper, inPieces: Bool) {
        (self.keeper, self.inPieces) = (keeper, inPieces)
    }

    mutating func hear(_ samples: ArraySlice<Float>) { places.hear(samples) }
    mutating func paused(at cut: Int) { places.paused(at: cut) }

    /// Nobody may have paused for a while.
    mutating func goOn(_ take: [Float], isLong: Bool) -> [LiveSegmentEvent] {
        guard inPieces else { return [] }
        var events: [LiveSegmentEvent] = []
        while let stretch = places.ended() {
            pieces.aim(until: stretch.upperBound) { [keeper] in Self.aimed(keeper, take, $0) }
            handOn(take, until: stretch.upperBound, isLong: isLong).map { events.append($0) }
        }
        return events
    }

    /// What is new of the joined take for whoever reads ahead, once it is surely a long one.
    mutating func handOn(_ take: [Float], until end: Int, isLong: Bool) -> LiveSegmentEvent? {
        guard inPieces, end > joined, isLong || take.count > AimedPieces.longest else { return nil }
        defer { joined = end }
        return .joined(samples: sound(take, joined..<end, stays: true), baseOffset: joined)
    }

    /// A stretch of the take as it is read.
    mutating func sound(_ take: [Float], _ range: Range<Int>, stays: Bool) -> [Float] {
        let heard = Array(take[range])
        // Up to here the take may still be aimed as a whole.
        if range.lowerBound == 0, !stays, let whole = Self.aimed(keeper, take, range) { return whole.sound }
        guard inPieces else { return heard }
        return pieces.sound(heard, from: range.lowerBound, stays: stays) { [keeper] in Self.aimed(keeper, take, $0) }
    }

    /// After the key: the whole take, or what is left of it.
    func end(_ take: [Float], cut: Int) -> (sound: [Float], signs: AimSigns?)? {
        if cut == 0, let whole = Self.aimed(keeper, take, 0..<take.count) { return whole }
        guard inPieces else { return nil }
        var pieces = pieces
        return (pieces.sound(take, from: 0, stays: true) { Self.aimed(keeper, take, $0) }, nil)
    }

    /// Static, so that `pieces` can change while this works.
    private static func aimed(_ keeper: OreKeeper, _ take: [Float], _ window: Range<Int>) -> (sound: [Float], signs: AimSigns?)? {
        let copy = Array(take[window])
        return keeper.aim([copy, copy, copy]).map { ($0.sound, $0.signs) }
    }
}

/// Gives a recording to the take as a microphone would (`RecordingSegmentAttachment`).
private actor PlayedCapture: AudioCapturing {
    typealias Aimed = (sound: [Float], signs: AimSigns?)
    private let aim: PlayedAim?
    private let timed: @Sendable (@Sendable () -> Aimed?) async -> Aimed?
    /// The app deletes its recording after the take. This one never was, and is nothing
    /// that somebody running this as root could miss.
    private static let noFile = URL.temporaryDirectory.appending(path: "asr-bench-no-recording.wav")
    private let samples: [Float]
    private let joined: PlayedMicrophones?
    private var sink: (@Sendable ([Float]) -> Void)?
    private var pieces: (@Sendable (LiveSegmentEvent) -> Void)?
    private var playing: Task<(cut: Int, sound: [Float], aim: PlayedAim?), Never>?
    private var endsUnbrokenSpeech = false
    private var streamsUnbrokenSpeech = false

    init(
        _ samples: [Float], _ joined: PlayedMicrophones?, _ aim: PlayedAim?,
        timed: @escaping @Sendable (@Sendable () -> Aimed?) async -> Aimed?
    ) {
        (self.samples, self.joined, self.aim, self.timed) = (samples, joined, aim, timed)
    }

    func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { pieces = sink }
    func setEndsUnbrokenSpeech(_ ends: Bool) { endsUnbrokenSpeech = ends }
    func setStreamsUnbrokenSpeech(_ enabled: Bool) { streamsUnbrokenSpeech = enabled }
    func startRecording() -> URL {
        let played = samples, joined = joined, sink = sink, pieces = pieces, aim = aim
        let endsUnbrokenSpeech = endsUnbrokenSpeech, streamsUnbrokenSpeech = streamsUnbrokenSpeech
        playing = Task.detached(priority: .userInitiated) {
            let began = ContinuousClock.now
            var segmenter = SpeechSegmenter()
            var quietest = endsUnbrokenSpeech ? QuietestPlace() : nil
            var places = streamsUnbrokenSpeech ? OverlappedStreamPolicy.places : nil
            var cut = 0, aim = aim
            // With one microphone what is played, with three what comes out of the joiner.
            var samples: [Float] = []
            samples.reserveCapacity(played.count)
            var overlapTail: [Float] = []
            func read(_ range: Range<Int>, stays: Bool = true) -> [Float] {
                aim?.sound(samples, range, stays: stays) ?? Array(samples[range])
            }
            for from in stride(from: 0, to: played.count, by: 1_600) {
                let to = min(from + 1_600, played.count)
                try? await Task.sleep(until: began.advanced(by: .seconds(Double(to) / 16_000)), clock: .continuous)
                let start = samples.count
                samples += joined?.hear(from..<to) ?? Array(played[from..<to])
                let end = samples.count
                guard end > start else { continue }
                sink?(Array(samples[start..<end]))
                let peak = samples[start..<end].reduce(0) { max($0, abs($1)) }
                quietest?.hear(samples[start..<end])
                places?.hear(samples[start..<end])
                aim?.hear(samples[start..<end])
                switch segmenter.observeEvent(peak: peak, count: end - start) {
                case .none: break
                case let .startSpeculative(offset):
                    if overlapTail.isEmpty {
                        pieces?(.startSpeculative(samples: read(cut..<cut + offset, stays: false), baseOffset: cut))
                    }
                case .cancelSpeculative: pieces?(.cancelSpeculative)
                case let .commit(count):
                    let baseOffset = cut
                    let segment = read(cut..<cut + count)
                    if let event = aim?.handOn(samples, until: cut + count, isLong: true) { pieces?(event) }
                    cut += count
                    quietest?.paused(at: cut)
                    places?.paused(at: cut)
                    aim?.paused(at: cut)
                    if streamsUnbrokenSpeech, !overlapTail.isEmpty {
                        let overlap = overlapTail.count
                        let combined = overlapTail + segment
                        overlapTail = []
                        pieces?(.commitOverlapped(
                            samples: combined,
                            baseOffset: baseOffset,
                            coreCount: count,
                            overlap: overlap,
                            endedUnbroken: false
                        ))
                    } else {
                        overlapTail = []
                        pieces?(.commit(segment))
                    }
                }
                while let stretch = quietest?.ended() {
                    pieces?(.unbroken(samples: read(stretch), baseOffset: stretch.lowerBound))
                }
                while end >= OverlappedStreamPolicy.begins, let stretch = places?.ended() {
                    guard stretch.lowerBound == cut else { continue }
                    let core = read(stretch), overlap = overlapTail.count, combined = overlapTail + core
                    if let event = aim?.handOn(samples, until: stretch.upperBound, isLong: true) { pieces?(event) }
                    cut += core.count
                    segmenter.consumeExternally(core.count)
                    overlapTail = Array(combined.suffix(OverlappedStreamPolicy.overlap))
                    pieces?(.commitOverlapped(
                        samples: combined, baseOffset: stretch.lowerBound, coreCount: core.count, overlap: overlap,
                        endedUnbroken: true
                    ))
                }
                aim?.goOn(samples, isLong: cut > 0).forEach { pieces?($0) }
            }
            return (cut, samples, aim)
        }
        return Self.noFile
    }
    /// The last sound was given.
    func ended() async {
        while playing == nil { try? await Task.sleep(for: .milliseconds(1)) }
        _ = await playing?.value
    }
    func freezeRecording() async -> CapturedRecording {
        var heard = await playing?.value ?? (cut: 0, sound: [], aim: nil)
        if let rest = joined?.end(), !rest.isEmpty {
            heard.sound += rest
            sink?(rest)
        }
        let take = heard
        let aimed = take.aim == nil ? nil : await timed { take.aim?.end(take.sound, cut: take.cut) }
        var recording = CapturedRecording(
            url: Self.noFile, duration: Double(heard.sound.count) / 16_000, samples: aimed?.sound ?? heard.sound,
            consumedSampleCount: heard.cut
        )
        (recording.isJoinedAtRelease, recording.aimSigns) = (aimed != nil, aimed?.signs)
        return recording
    }
    func stopRecording() -> (url: URL, duration: TimeInterval) {
        (Self.noFile, Double(samples.count) / 16_000)
    }
    func takeBufferedSamples() -> [Float]? { joined == nil && aim == nil ? samples : nil }
    func abortRecording() { playing?.cancel() }
}

private actor HeldText: TextInserting {
    private(set) var words = 0
    func insert(_ text: String, into _: TargetApplication?) { words = text.split(whereSeparator: \.isWhitespace).count }
    func pressReturn() {}
    nonisolated func frontmostApplication() -> TargetApplication? { nil }
}

private struct NoOverlay: OverlayPresenting {
    func present(_: DictationState, elapsed _: TimeInterval) async {}
    func dismiss() async {}
    func presentNotice(_: DictationNotice) async {}
}

private struct NoSounds: Sounding {
    func playAttention() async {}
}

private struct TakeTimingOptions {
    var clips: [URL] = [], voice = URL(fileURLWithPath: "/"), cleaner = URL(fileURLWithPath: "/")
    var helper: URL?, leader: URL?, whisper: URL?
    var seconds = [5, 10, 20], ways: [TakeTimingWay] = [.lock, .helper, .cleaner, .both], runs = 11
    var speakerDir: URL?, modelDir: URL?
    var endsWhole = false
    var doors = [LeadingEnglishSource.Door.loudest]
    var streamLong = false, takesEach = false
    var mics = [TakeTimingMics.one]
}

private func stopTiming(_ why: String, _ code: Int32) -> Never {
    writeStderr("error: \(why)")
    exit(code)
}

private func parseTakeTimingArgs(_ args: [String]) -> TakeTimingOptions {
    func refuse() -> Never {
        stopTiming(
            "usage: asr-bench time-take <clip.wav>… --voice <wav> --cleaner <bin> (--helper <gguf> | --leader <gguf>) [--seconds 5,10,20]"
                + " [--ways today,lock,helper,cleaner,both] [--runs 11] [--speaker-dir <dir>] [--model-dir <dir>]", 64
        )
    }
    var options = TakeTimingOptions(), named: Set<String> = [], rest = args[...]
    while let arg = rest.popFirst() {
        guard arg.hasPrefix("--") else {
            options.clips.append(URL(fileURLWithPath: arg))
            continue
        }
        if arg == "--each" {
            guard named.insert(arg).inserted else { refuse() }
            options.takesEach = true
            continue
        }
        if arg == "--stream-long" {
            guard named.insert(arg).inserted else { refuse() }
            options.streamLong = true
            continue
        }
        guard let value = rest.popFirst(), named.insert(arg).inserted else { refuse() }
        let file = URL(fileURLWithPath: value)
        switch arg {
        case "--voice": options.voice = file
        case "--cleaner": options.cleaner = file
        case "--whisper": options.whisper = file
        case "--helper": options.helper = file
        case "--leader": options.leader = file
        case "--speaker-dir": options.speakerDir = file
        case "--model-dir": options.modelDir = file
        case "--seconds": options.seconds = value.split(separator: ",").compactMap { Int($0) }
        case "--ways": options.ways = value.split(separator: ",").compactMap { TakeTimingWay(rawValue: String($0)) }
        case "--runs": options.runs = Int(value) ?? 0
        case "--ends":
            guard value == "whole" else { refuse() }
            options.endsWhole = true
        case "--mics":
            options.mics = value.split(separator: ",").compactMap { TakeTimingMics(rawValue: String($0)) }
            guard options.mics.count == value.split(separator: ",").count, !options.mics.isEmpty else { refuse() }
        case "--door":
            options.doors = value.split(separator: ",").compactMap { LeadingEnglishSource.Door(rawValue: String($0)) }
            guard options.doors.count == value.split(separator: ",").count, !options.doors.isEmpty else { refuse() }
        default: refuse()
        }
    }
    guard !options.clips.isEmpty, named.isSuperset(of: ["--voice", "--cleaner"]),
          (options.helper == nil) != (options.leader == nil), options.runs > 0,
          !options.seconds.isEmpty, options.seconds.allSatisfy({ $0 > 0 }), !options.ways.isEmpty else { refuse() }
    return options
}
