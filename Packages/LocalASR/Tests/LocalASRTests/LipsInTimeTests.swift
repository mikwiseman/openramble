#if os(macOS)
import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Whether the lips' answer arrives before the text goes out, for a real film on this
/// machine. It goes the app's own way of a whispered take: the pictures come one by one
/// while the key is held, the key goes up, and the lips, Voice 5.1 and the English model
/// decide together. Only the face finder is left out: the mouth was cut out before.
///
/// It needs files that aren't in the repository, so it runs only where they are named:
///
/// ```
/// OPENRAMBLE_TEST_LIPS=/path/to/lips.gguf \
/// OPENRAMBLE_TEST_VOICE=/path/to/the/folder/with/voice/5.1 \
/// OPENRAMBLE_TEST_ENGLISH_EAR=/path/to/second-ear-en-Q3_K_S.gguf \
/// OPENRAMBLE_TEST_FILMS=/path/to/folder \
///   swift test --package-path Packages/LocalASR --filter LipsInTimeTests
/// ```
///
/// A film is three files: `NAME.f32`, its sound with 16,000 numbers a second, and
/// `NAME.lip` and `NAME.face`, 25 grey pictures of 96 x 96 a second. In its sound somebody
/// else has to speak, as loud as the person: where both ears hear the same sentence,
/// Ramble doesn't wait for the lips. The test prints times, never words.
@MainActor
final class LipsInTimeTests: XCTestCase {
    func testTheLipsOfARealFilmArriveBeforeTheText() async throws {
        let named = ProcessInfo.processInfo.environment
        guard let lips = named["OPENRAMBLE_TEST_LIPS"].flatMap(LipReadingPolicy.LocalModelPath.init),
              let voice = named["OPENRAMBLE_TEST_VOICE"], let english = named["OPENRAMBLE_TEST_ENGLISH_EAR"],
              let folder = named["OPENRAMBLE_TEST_FILMS"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_LIPS, _VOICE, _ENGLISH_EAR and _FILMS")
        }
        let transcriber = LocalTranscriber()
        let ear = CohereSecondEar(file: URL(fileURLWithPath: english), published: CohereSecondEar.published) { OreScribeReader($0) }
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: voice))
        let isWhole = await withCheckedContinuation { done in ear.prepare { done.resume(returning: $0) } }
        XCTAssertTrue(isWhole, "not a published English model")
        let joiner = NotingJoiner(makeOreLipPieceJoiner(modelPath: lips, personal: nil, transcriber: transcriber))
        let films = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".lip") }.sorted()
        XCTAssertFalse(films.isEmpty)
        // The first take of all warms the readers up, as `prepare` does at the key-down.
        for (n, name) in (films.prefix(1) + films).enumerated() {
            let film = try Film(folder: URL(fileURLWithPath: folder), name: String(name.dropLast(4)))
            let took = try await take(film, transcriber: transcriber, ear: ear, joiner: joiner)
            print(String(
                format: "lips in time: film %.1f s, ms after the key: Voice 5.1 %.0f, lips %@, text %.0f, lips counted: %@%@",
                film.seconds, took.voice, took.lips.map { String(format: "%.0f", $0) } ?? "never", took.text,
                took.sawLips ? "yes" : "no", n == 0 ? " (warming up)" : ""
            ))
            guard n > 0 else { continue }
            XCTAssertNotNil(took.lips, "\(film.seconds) s: the lips never answered")
            XCTAssertTrue(took.sawLips, "\(film.seconds) s: the text went out without the lips")
            // Whoever whispered for half a minute waits a second longer (`LipPatience`).
            XCTAssertLessThan(took.text, 3_000 + 50 * max(0, film.seconds - 12), "\(film.seconds) s")
        }
    }

    /// What it costs to read a whisper beside others once more, following the person's voice
    /// (`SecondEarSource.followingEnglish`), for people without a camera. It needs no lips and
    /// of a film only the sound.
    func testHowMuchLongerTheReadingThatFollowsTheVoiceTakes() async throws {
        let named = ProcessInfo.processInfo.environment
        guard let voice = named["OPENRAMBLE_TEST_VOICE"], let english = named["OPENRAMBLE_TEST_ENGLISH_EAR"],
              let folder = named["OPENRAMBLE_TEST_FILMS"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_VOICE, _ENGLISH_EAR and _FILMS")
        }
        let transcriber = LocalTranscriber()
        let ear = CohereSecondEar(file: URL(fileURLWithPath: english), published: CohereSecondEar.published) { OreScribeReader($0) }
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: voice))
        let isWhole = await withCheckedContinuation { done in ear.prepare { done.resume(returning: $0) } }
        XCTAssertTrue(isWhole, "not a published English model")
        let films = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".f32") }.sorted()
        XCTAssertFalse(films.isEmpty)
        for name in films {
            let film = try Film(folder: URL(fileURLWithPath: folder), name: String(name.dropLast(4)))
            // Each reading by itself, for a machine on which the time is over before both are there.
            let begun = ContinuousClock.now
            let free = await ear.readWithCertainty(film.sound)?.map(\.text).joined(separator: " ")
            let between = ContinuousClock.now, somebody = try Self.somebody(in: film.sound)
            let own = await ear.read(film.sound, knowing: free ?? "", speakerConditioning: somebody, isWhispered: true)
            XCTAssertNotNil(free)
            XCTAssertNotNil(own, "the English model knows no voices")
            print(String(
                format: "whisper of %.1f s, ms for a reading by itself: free %.0f, following the voice %.0f", film.seconds,
                begun.duration(to: between) / .milliseconds(1), between.duration(to: .now) / .milliseconds(1)
            ))
            for n in 0...2 {
                // The engine keeps the last sound it heard. Each take has one of its own.
                let today = try await take(film.softer(2 * n + 1), transcriber: transcriber, ear: ear, follows: false)
                let new = try await take(film.softer(2 * n + 2), transcriber: transcriber, ear: ear, follows: true)
                print(String(
                    format: "whisper of %.1f s without a camera, ms after the key: Voice 5.1 %.0f, today %.0f, following the voice %.0f, it was %@%@",
                    film.seconds, new.voice, today.text, new.text, new.followed ?? "not asked", n == 0 ? " (warming up)" : ""
                ))
                guard n > 0 else { continue }
                let longest = SecondEarSource.limit(forSamples: film.sound.count) / .milliseconds(1)
                XCTAssertLessThan(new.text, new.voice + max(longest, 2_500) + 300, "`whisperPatience`")
            }
        }
    }

    /// What a whisper waits for after the system took the models' pages back, and what it
    /// costs to bring them into memory when the key goes down. Four takes of each film: twice
    /// with everything still in memory, twice after all three files were dropped from it.
    ///
    /// Run it on this commit and on the one before it. There the line with `wake` has to go.
    /// To see a Mac with less memory, let another program hold the rest of it meanwhile.
    func testAWhisperAfterTheSystemTookTheModelsBack() async throws {
        let named = ProcessInfo.processInfo.environment
        guard let lips = named["OPENRAMBLE_TEST_LIPS"].flatMap(LipReadingPolicy.LocalModelPath.init),
              let voice = named["OPENRAMBLE_TEST_VOICE"], let english = named["OPENRAMBLE_TEST_ENGLISH_EAR"],
              let folder = named["OPENRAMBLE_TEST_FILMS"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_LIPS, _VOICE, _ENGLISH_EAR and _FILMS")
        }
        let transcriber = LocalTranscriber(), voiceFolder = URL(fileURLWithPath: voice)
        let ear = CohereSecondEar(file: URL(fileURLWithPath: english), published: CohereSecondEar.published) { OreScribeReader($0) }
        try await transcriber.prepare(modelDirectory: voiceFolder)
        let isWhole = await withCheckedContinuation { done in ear.prepare { done.resume(returning: $0) } }
        XCTAssertTrue(isWhole, "not a published English model")
        let joiner = NotingJoiner(makeOreLipPieceJoiner(modelPath: lips, personal: nil, transcriber: transcriber))
        let voices = try FileManager.default.contentsOfDirectory(at: voiceFolder, includingPropertiesForKeys: nil)
        let files = try [("English", URL(fileURLWithPath: english)), ("lips", URL(fileURLWithPath: lips.path))].map { try MappedFile($0, $1) }
            + voices.filter { $0.pathExtension == "gguf" }.map { try MappedFile("Voice 5.1", $0) }
        let films = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".lip") }.sorted()
        XCTAssertFalse(films.isEmpty)
        watched = files
        for (n, name) in (films.prefix(1) + films).enumerated() {
            let film = try Film(folder: URL(fileURLWithPath: folder), name: String(name.dropLast(4)))
            for round in 0..<4 {
                let isDropped = round % 2 == 1
                if isDropped { files.forEach { $0.drop() } }
                let before = files.map(\.share), read = DiskReads.now()
                let took = try await take(film.softer(10 * n + round + 1), transcriber: transcriber, ear: ear, joiner: joiner)
                print(String(
                    format: "models %@: film %.1f s, ms after the key: Voice 5.1 %.0f, lips %@, text %.0f, lips counted: %@, "
                        + "read %.0f MB while the key was held, %.0f MB after it, in memory before the key: %@, when it came up: %@%@",
                    isDropped ? "dropped" : "in memory", film.seconds, took.voice,
                    took.lips.map { String(format: "%.0f", $0) } ?? "never", took.text, took.sawLips ? "yes" : "no",
                    took.readAtKey - read, DiskReads.now() - took.readAtKey,
                    zip(files, before).map { "\($0.name) \(Int($1 * 100))%" }.joined(separator: " "),
                    zip(files, took.shares).map { "\($0.name) \(Int($1 * 100))%" }.joined(separator: " "),
                    n == 0 ? " (warming up)" : ""
                ))
            }
        }
        // What every other dictation pays for it: all of the file is there already.
        for _ in 0..<3 {
            let begun = ContinuousClock.now
            ear.prepare()
            _ = await withCheckedContinuation { done in ear.prepare { done.resume(returning: $0) } }
            print(String(format: "bringing the English model back where nothing is missing: %.1f ms", begun.duration(to: .now) / .milliseconds(1)))
        }
    }

    /// The files whose share in memory `take` notes when the key comes up.
    private var watched: [MappedFile] = []

    /// A made-up voice, heard in every 80 ms. Without those steps the reading that follows a
    /// voice gives no answer at all.
    private static func somebody(in sound: [Float]) throws -> SpeakerConditioning {
        try XCTUnwrap(SpeakerConditioning(
            ownerEmbedding: .init(repeating: 0.0625, count: 256),
            fddt: (0...sound.count / 1_280).flatMap { _ in [0.4, 0.1, 0.1, 1] as [Float] }
        ))
    }

    private struct Took {
        var voice = 0.0, lips: Double?, text = 0.0, sawLips = false, followed: String?
        var readAtKey = 0.0, shares: [Double] = []
    }

    private func take(
        _ film: Film, transcriber: LocalTranscriber, ear: CohereSecondEar, joiner: NotingJoiner? = nil, follows: Bool = true
    ) async throws -> Took {
        let inserter = Inserter(), camera = FilmCamera(film: film), heard = Moment(), asked = Moment(), followed = Moment()
        let controller = DictationController(
            capture: FilmCapture(film: film), transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let read = try await transcriber.transcribe(samples: samples)
                heard.note()
                // Voice Lock's own numbers aren't here. Reading with them takes as long.
                return ASRResult(
                    text: read.text, words: read.words, audioDuration: read.audioDuration,
                    processingDuration: read.processingDuration, usedSpeakerConditioning: true
                )
            },
            inserter: inserter, overlay: NoOverlay(), sounds: NoSounds()
        )
        let somebody = try Self.somebody(in: film.sound)
        var source = SecondEarSource(
            taught: [], readers: [.english: { samples, first in await ear.read(samples, knowing: first) }], isEnglish: { _ in true }
        )
        source.sureEnglish = { await ear.readWithCertainty($0) }
        let follow: @Sendable (String, [Float]) async -> String? = {
            asked.note()
            let own = await ear.read($1, knowing: $0, speakerConditioning: somebody, isWhispered: true)
            if own != nil { followed.note() }
            return own
        }
        source.followingEnglish = follows ? follow : nil
        source.lipListeners = LipListeners(
            judge: { await ear.judge($0, in: $1) }, follow: follow,
            // Somebody as loud as the person: the voice doesn't sound like theirs. If it did, both
            // ears that hear the same would be believed, and not a mouth that says something else.
            likeness: { _ in [0.1] }
        )
        controller.secondEar = { source }
        controller.expectsEnglish = true
        controller.voiceCleaner = { VoiceCleanerSource { NoCleaner() } }
        controller.takeMicrophone = { "built-in" }
        if let joiner {
            controller.lipReading = {
                LipReadingSource(
                    config: .init(
                        isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true,
                        isPlatformSupported: true, deadline: .seconds(5)
                    ),
                    camera: camera, joiner: joiner, acoustics: Whispered(), isVoiceLockOn: { true },
                    coordinator: LipTakeCoordinator(knowsMouth: true)
                )
            }
        }
        var took = Took(), written: ContinuousClock.Instant?
        controller.onTakeSigns = { took.sawLips = $0.sawLips }
        controller.onStateChange = { if $0 == .inserting, written == nil { written = .now } }
        joiner?.answered.clear()
        // As the app does it when the key goes down.
        ear.prepare()
        transcriber.readAheadImmediately()
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { joiner == nil ? controller.state == .listening : camera.isOver() }
        (took.readAtKey, took.shares) = (DiskReads.now(), watched.map(\.share))
        let key = ContinuousClock.now
        controller.stop(releasedAt: key)
        try await until { controller.state == .idle }
        func after(_ instant: ContinuousClock.Instant?) -> Double? { instant.map { key.duration(to: $0) / .milliseconds(1) } }
        took.voice = after(heard.at) ?? 0
        took.lips = after(joiner?.answered.at)
        took.followed = asked.at.map { _ in followed.at == nil ? "too late" : "in time" }
        // A sentence that waits for a click is never inserted: it is there when all is over.
        took.text = after(written) ?? after(.now) ?? 0
        return took
    }

    private func until(_ isTrue: @MainActor () -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while !isTrue() {
            guard ContinuousClock.now < end else { return XCTFail("waited too long", line: line) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

private struct Film: Sendable {
    let sound: [Float], lip: [UInt8], face: [UInt8]
    var seconds: Double { Double(sound.count) / 16_000 }
    var pictures: Int { min(lip.count, face.count) / LipCutFrame.pixelsPerCrop }

    /// The same by so many ten thousandths softer.
    func softer(_ steps: Int) -> Film { Film(sound: sound.map { $0 * (1 - Float(steps) * 0.0001) }, lip: lip, face: face) }

    private init(sound: [Float], lip: [UInt8], face: [UInt8]) { (self.sound, self.lip, self.face) = (sound, lip, face) }

    init(folder: URL, name: String) throws {
        func bytes(_ kind: String) throws -> Data { try Data(contentsOf: folder.appending(path: "\(name).\(kind)")) }
        // Without a camera nobody asks for them.
        (lip, face) = ([UInt8]((try? bytes("lip")) ?? Data()), [UInt8]((try? bytes("face")) ?? Data()))
        sound = try bytes("f32").withUnsafeBytes { raw in
            (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: 4 * $0, as: Float.self) }
        }
    }
}

/// How much of a file is in memory, also of the parts that a model has open.
private final class MappedFile {
    let name: String
    private let file: FileHandle, path: String, start: UnsafeMutableRawPointer, size: Int

    init(_ name: String, _ url: URL) throws {
        (file, path) = (try FileHandle(forReadingFrom: url), url.resolvingSymlinksInPath().path)
        size = Int(try file.seekToEnd())
        guard let start = mmap(nil, size, PROT_READ, MAP_SHARED, file.fileDescriptor, 0), start != MAP_FAILED else {
            throw CocoaError(.fileReadUnknown)
        }
        (self.name, self.start) = (name, start)
    }

    deinit { munmap(start, size) }

    var share: Double {
        let page = Int(getpagesize()), count = (size + page - 1) / page
        #if canImport(Darwin)
        var pages = [CChar](repeating: 0, count: count)
        #else
        var pages = [UInt8](repeating: 0, count: count)
        #endif
        guard mincore(start, size, &pages) == 0 else { return -1 }
        return Double(pages.count { $0 & 1 != 0 }) / Double(count)
    }

    /// As the system does it when memory is short.
    func drop() {
        #if canImport(Darwin)
        msync(start, size, MS_INVALIDATE)
        #else
        // Linux keeps every page that a program still has open, so the models let go of theirs first.
        for line in (try? String(contentsOfFile: "/proc/self/maps", encoding: .utf8))?.split(separator: "\n") ?? [] where line.hasSuffix(path) {
            let ends = line.prefix { $0 != " " }.split(separator: "-").compactMap { UInt(String($0), radix: 16) }
            madvise(UnsafeMutableRawPointer(bitPattern: ends[0]), Int(ends[1] - ends[0]), MADV_DONTNEED)
        }
        posix_fadvise(file.fileDescriptor, 0, 0, POSIX_FADV_DONTNEED)
        #endif
    }
}

/// What this process has read from the disk, in MB. Pages of mapped files count, too.
private enum DiskReads {
    static func now() -> Double {
        #if canImport(Darwin)
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Double(usage.ri_diskio_bytesread) / 1e6 : -1
        #else
        let lines = (try? String(contentsOfFile: "/proc/self/io", encoding: .utf8))?.split(separator: "\n") ?? []
        return lines.first { $0.hasPrefix("read_bytes") }.flatMap { Double($0.split(separator: " ")[1]) }.map { $0 / 1e6 } ?? -1
        #endif
    }
}

/// When something happened for the last time.
private final class Moment: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: ContinuousClock.Instant?
    var at: ContinuousClock.Instant? { lock.withLock { instant } }
    func note() { lock.withLock { instant = .now } }
    func clear() { lock.withLock { instant = nil } }
}

/// The app's joiner, and when the lips had their sentence.
private struct NotingJoiner: LipPieceJoining {
    let real: any LipPieceJoining
    let answered = Moment()
    init(_ real: any LipPieceJoining) { self.real = real }

    var isReady: Bool { get async { await real.isReady } }
    func wake() async { await real.wake() }
    func beginTake(session: DictationSessionID, gridStart: Double) async { await real.beginTake(session: session, gridStart: gridStart) }
    func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async { await real.feedCut(cut, session: session) }
    func cancelTake(session: DictationSessionID) async { await real.cancelTake(session: session) }
    func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { try await real.joinPiece(request) }
    func look(_ request: LipLookRequest) async -> LipReading? {
        let reading = await real.look(request)
        if reading != nil { answered.note() }
        return reading
    }
}

/// Shows the film's pictures at the pace of a camera.
private final class FilmCamera: LipCameraCapturing, @unchecked Sendable {
    private struct Take: LipCameraTake {
        let sessionID: DictationSessionID
        let start: Double
        let cuts: AsyncStream<LipCutFrame>
        let all: [LipCutFrame]
        func cancel() async {}
        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            LipCutTakeSnapshot(cameraUID: "film", audioStartTimestamp: start, audioEndTimestamp: audioEndTimestamp, cuts: all)
        }
    }

    private let film: Film
    private let lock = NSLock()
    private var ended = false
    init(film: Film) { self.film = film }
    func isOver() -> Bool { lock.withLock { ended } }
    func cancelAll() {}

    func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
        let size = LipCutFrame.pixelsPerCrop, film = film
        let all = (0..<film.pictures).map { (n: Int) -> LipCutFrame in
            let picture: Range<Int> = n * size..<(n + 1) * size
            let time: Double = audioStartTimestamp + Double(n) / 25
            return LipCutFrame(timestampSeconds: time, lip: Array(film.lip[picture]), face: Array(film.face[picture]), faceSeen: true)
        }
        let (cuts, feed) = AsyncStream.makeStream(of: LipCutFrame.self), begun = ContinuousClock.now
        Task.detached { [self] in
            for (n, cut) in all.enumerated() {
                try? await Task.sleep(until: begun + .milliseconds(40 * n), clock: .continuous)
                feed.yield(cut)
            }
            feed.finish()
            lock.withLock { ended = true }
        }
        return Take(sessionID: session, start: audioStartTimestamp, cuts: cuts, all: all)
    }
}

private actor FilmCapture: AudioCapturing {
    private let film: Film
    private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
    private let file = URL.temporaryDirectory.appending(path: "lips-in-time-\(UUID().uuidString).wav")
    init(film: Film) { self.film = film }

    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async { self.sink = sink }
    func startRecording() async throws -> URL {
        // The first look at the sound opens the lips while the key is held.
        sink?(.look(samples: Array(film.sound.prefix(16_000)), baseOffset: 0))
        return file
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, film.seconds) }
    func freezeRecording() async throws -> CapturedRecording {
        var recording = CapturedRecording(
            url: file, duration: film.seconds, samples: film.sound, microphone: TakeMicrophone(kind: .builtIn, sampleRate: 48_000)
        )
        // A whisper beside others, as the small network says it of such a take.
        recording.aimSigns = AimSigns([1, 0, 0, 0, 0, 0])
        return recording
    }
    func abortRecording() async {}
}

private struct Whispered: LipAcousticClassifying {
    func classify(samples _: [Float], sampleRate _: Int) -> LipReadingPolicy.AcousticCondition { .whisper }
}

/// With Voice Lock on, the app has one at every take. It cleans no whispers.
private final class NoCleaner: VoiceCleanerTakeRunning {
    var isOwnerValid: Bool { true }
    func hear(_: [Float]) {}
    func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
    func cancel() {}
}

private struct Inserter: TextInserting {
    func insert(_: String, into _: TargetApplication?) async throws {}
    func pressReturn() async throws {}
    func frontmostApplication() -> TargetApplication? { nil }
}

private struct NoOverlay: OverlayPresenting {
    func present(_: DictationState, elapsed _: TimeInterval) async {}
    func dismiss() async {}
    func presentNotice(_: DictationNotice) async {}
}

private struct NoSounds: Sounding {
    func playAttention() async {}
}
#endif
