@preconcurrency import AVFoundation
import CoreAudio
@testable import DictationAudio
import DictationCore
import Foundation
import LocalASR
import XCTest

/// Ramble itself writes down what somebody said in the whisper round.
///
/// `read.sh` lays this file beside the app's own tests, sets it up and runs it, once for each
/// person and row. All of `AppState` is the real one, with the real models, and it decides
/// everything. Only the edges are ours: the key is pressed in code, the three microphones and
/// the camera play a recording in its own time, and the words land in a list instead of a field.
@MainActor
final class WhisperReader: XCTestCase {
    func test() async throws {
        guard let job = Job(ProcessInfo.processInfo.environment) else { throw XCTSkip("read.sh runs this.") }
        try Self.checkThatTheNetworkIsShut()
        let desk = try await Desk(job)
        try await desk.read()
        await desk.close()
    }

    /// Even this Mac itself must be out of reach.
    private static func checkThatTheNetworkIsShut() throws {
        let end = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(end) }
        var here = sockaddr_in()
        here.sin_family = sa_family_t(AF_INET)
        here.sin_port = in_port_t(9).bigEndian
        here.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian
        let answer = withUnsafePointer(to: &here) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(end, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard answer == -1, errno == EPERM else { throw Trouble("The network is open. Start this with read.sh.") }
    }
}

/// The two rows of the rule, by the names that `count.py` has for them.
enum Row: String, Encodable {
    /// Both samples given, "Read my lips" on.
    case ramble
    /// The microphones aim and "More accurate English" is there, as in the row above. No voice, no camera.
    /// A new Ramble has both off, so this isn't how it comes out of the box, and RULE.md says so.
    case untaught = "ramble-new"
}

struct Job {
    /// Everybody of the whisper round.
    let shelf: URL
    /// A number, such as "007".
    let person: String
    let row: Row
    let mayTry: Bool
    /// One line of JSON for each take is added here.
    let out: URL
    /// The folder that stands for Application Support. `read.sh` puts the models in and deletes it afterwards.
    let root: URL
    let version: String
    let build: String
    let commit: String

    init?(_ given: [String: String]) {
        guard let shelf = given["WHISPERS"], let person = given["PERSON"], let row = given["ROW"].flatMap(Row.init),
              let out = given["OUT"], let root = given["ROOT"], let version = given["VERSION"],
              let build = given["BUILD"], let commit = given["COMMIT"] else { return nil }
        (self.person, self.row, mayTry) = (person, row, given["TRY"] == "1")
        (self.version, self.build, self.commit) = (version, build, commit)
        self.shelf = URL(fileURLWithPath: shelf, isDirectory: true)
        self.out = URL(fileURLWithPath: out)
        self.root = URL(fileURLWithPath: root, isDirectory: true)
    }
}

/// What is written for each take.
struct Line: Encodable {
    struct Lips: Encodable {
        /// They had a say in the words.
        let used: Bool
        /// What became of them, in the app's own words (`LipsReport.Outcome`).
        let outcome: String
        /// How many percent of the pictures showed the face, and how many pictures came in a second.
        let face: Int?
        let pictures: Int?
    }

    let person: String
    let take: String
    let at: Int
    let kind: String
    let room: String?
    let row: Row
    /// What stands in the field without a click.
    let text: String
    /// What waited for a click instead, and why.
    let waited: String
    let why: String?
    /// Which of the two samples Ramble took: "aloud", "whispered".
    let samples: [String]
    /// The small network aimed the three microphones.
    let aimed: Bool
    /// Nil where the camera stayed shut.
    let lips: Lips?
    /// What the app told the person about this take (`NoticeTopic`), like "tooQuiet".
    let notices: [String]
    /// From the end of the sound until Ramble was done.
    let seconds: Double
    let version: String
    let build: String
    let commit: String
    let models: [String: String]
}

/// A MacBook with Ramble on it and one person in front.
@MainActor
final class Desk {
    /// The camera of a MacBook was seen to give its first picture about so long after the key.
    nonisolated static let untilTheCameraSees = 0.6
    nonisolated static let microphone = "BuiltInMicrophoneDevice"

    private let job: Job
    private let takes: WhisperTakes
    private let models: [String: String]
    private let key = FakeHotkeyMonitor()
    private let field = FakeInserter()
    private let window = FakeOverlay()
    private let aim: WatchedAim
    private let transcriber: (any DictationRecognizing)?
    private let state: AppState
    /// Those of the two that Ramble took.
    private var samples: [String] = []

    init(_ job: Job) async throws {
        self.job = job
        let takes = try WhisperTakes(of: job.person, in: job.shelf, mayTry: job.mayTry)
        self.takes = takes
        // Without this file the app has no aiming, and without aiming no lips. It would say nothing about it.
        guard let aimFile = OreKeeper.bundledModelURL() else { throw Trouble("aim-at-me.bin isn't in this build.") }
        guard OreWhisperOwner.bundledModelURL() == nil else { throw Trouble("whisper-owner.bin belongs into early versions only.") }
        // The app's lesson asks macOS for the microphone, although none is opened here.
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Trouble("Allow the microphone for the app that runs read.sh, in System Settings > Privacy & Security.")
        }
        let paths = AppPaths(root: job.root)
        models = try Self.sums(aimFile, below: paths.models())

        // What isn't named here is what ships.
        var edges = AppEnvironment.system()
        guard let provider = edges.threeMicProvider else { throw Trouble("The three microphones rest in this version.") }
        let aim = WatchedAim(provider)
        (self.aim, transcriber) = (aim, edges.localTranscriber)
        edges.defaults.set(true, forKey: "onboardingCompleted")
        edges.defaults.set(false, forKey: "detectCalls")
        edges.paths = paths
        edges.permissions = FakePermissions()
        edges.accessibilityManager = FakeAccessibilityManager()
        edges.hotkeyMonitor = key
        (edges.lastTakeShortcutMonitor, edges.recordingShortcutMonitor, edges.screenRecordingShortcutMonitor) = (nil, nil, nil)
        (edges.editSelectionShortcutMonitor, edges.momentFlagShortcutMonitor) = (nil, nil)
        edges.mediaTransportDriver = NoOpMediaTransportDriver()
        edges.soundVolumeDriver = NoOpSoundVolumeDriver()
        edges.microphoneLevelDriver = NoOpMicrophoneLevelDriver()
        edges.spacebarPauseInterceptor = NoOpSpacebarPauseInterceptor()
        edges.protectedInputDevice = { _ in nil }
        edges.activeInputDeviceUID = { _ in Self.microphone }
        edges.inserter = field
        edges.targetApplicationSnapshot = {
            TargetApplication(bundleIdentifier: "com.apple.TextEdit", processIdentifier: getppid(), localizedName: "TextEdit")
        }
        edges.overlay = window
        edges.makeSounds = { _ in SilentSounds() }
        edges.makeCapture = { folder, onFailure, onSamples, onMemoryLimit, device in
            MicrophoneCapture(
                directory: folder, onFailure: onFailure, onSamples: onSamples, onMemoryLimitReached: onMemoryLimit,
                preferredInputDevice: device,
                openInput: { _ in throw Trouble("Ramble wanted one microphone, and there are only three.") },
                threeMicProvider: aim,
                openThreeMicInput: { _, _, _ in onStage.now.map(TapeInput.init) }
            )
        }
        edges.makeLipCamera = { LipCameraCapture(cutter: LiveVisionFaceFinder(), backend: FilmCamera()) }
        edges.readScreenCapturePermissionState = { (.granted, .granted) }
        edges.requestCamera = { true }
        edges.requestMicrophoneAccess = { true }
        edges.activateApplication = {}
        edges.modelDownloader = NoDownloads()
        edges.focusedFieldReader = FakeFocusedField()
        edges.typingProtection = { .off }
        edges.copyText = { _ in }
        edges.keyboardLanguages = { KeyboardLanguages(current: "en", enabled: ["en"]) }
        edges.workspaceNotifications = NotificationCenter()
        edges.notifications = NotificationCenter()
        edges.keyboardNotifications = NotificationCenter()
        edges.cleanupLegacyAgentStaging = {}
        edges.announcer = FakeAnnouncer()
        edges.lessons = nil
        state = AppState(environment: edges)
    }

    /// SHA-256 of every file that has a say in the words, by its place in the folder of models.
    private static func sums(_ aimFile: URL, below folder: URL) throws -> [String: String] {
        let verifier = ModelVerifier()
        var sums = [aimFile.lastPathComponent: try verifier.sha256(of: aimFile, path: aimFile.lastPathComponent)]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appending(path: path)
            guard !path.contains("/."), try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            sums[path] = try verifier.sha256(of: file, path: path)
        }
        return sums
    }

    func read() async throws {
        let level = try await level()
        await state.refreshModelState()
        try await wait(for: "Ramble's model") { state.isEngineReady }
        try await wait(for: "the model of voices") { state.diarizationModelState.isReady }
        try await wait(for: "\"More accurate English\"") { state.secondEars.englishJudge != nil }
        switch job.row {
        case .ramble: try await teach()
        // As its row in Settings does it.
        case .untaught: state.early.choices[Experiment.aimAtMe.id] = true
        }
        try await wait(for: "the aim") { state.threeMicProvider?.aims() == true }
        guard state.checksWordsTwice, state.readsMyLips == (job.row == .ramble), state.knowsVoice == samples.contains("aloud") else {
            throw Trouble("Ramble isn't set up as the row says.")
        }
        for take in takes.takes where !take.kind.isSample {
            let line = try await line(for: take)
            guard try await self.level() == level else { throw Trouble("Somebody turned this Mac's microphone up or down meanwhile.") }
            try write(line)
        }
    }

    /// How far this Mac's own microphone is turned up. It hears nothing here, but Ramble asks it before every
    /// dictation, and without an answer it would silently stop asking whether only others spoke.
    private func level() async throws -> Double {
        guard let level = await AppState.inputLevel(of: state.preferredInputDeviceID) else {
            throw Trouble("This Mac has no microphone that says how far it is turned up. Take a MacBook, with its own microphone chosen.")
        }
        return level
    }

    func close() async {
        // The engine gives its place on the graphics chip back only while the program still runs.
        await transcriber?.unload()
    }

    // MARK: The two samples, and the lips

    private func teach() async throws {
        try await wait(for: "the reader of lips") { state.voicePack.readyFiles[.lipReader] != nil }
        try await lesson(.aloud) { state.startVoiceLockTeaching() }
        // Ramble compares a whisper with the voice, so without the voice there is nothing to teach.
        if state.knowsVoice { try await lesson(.lesson) { state.startVoiceLockExtraMarkTeaching(.whispered) } }
        // The first click on "Read my lips" on Home. Whoever lacks a sample is asked for it there, and passes it over.
        let asks = state.turnOnLips()
        guard asks == nil || samples.count < 2 else { throw Trouble("\"Read my lips\" needs something first.") }
        try await wait(for: "\"Read my lips\"") { state.lipsAreReady }
    }

    /// The app's own lesson, and the recording is what it hears.
    private func lesson(_ kind: WhisperTakes.Kind, begin: () -> Void) async throws {
        let tape = try Tape(takes.sound(of: takes.takes.first { $0.kind == kind }!))
        let name = kind == .aloud ? "aloud" : "whispered"
        onStage.now = tape
        begin()
        // The end of the lesson before still stands there until this one listens.
        try await wait(for: "the lesson") { if case .listening = state.voiceLockTeachingState { true } else { false } }
        // It takes the person's time, and a moment to think about the last piece.
        let end = ContinuousClock.now + .seconds(tape.seconds + 5)
        var heard = "nothing was heard"
        while state.voiceLockTeachingState != .completed, .now < end {
            if case let .listening(counted, needed, _, _, feedback) = state.voiceLockTeachingState {
                heard = "\(counted) of \(needed) seconds counted\(feedback.map { ", \($0)" } ?? "")"
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard state.voiceLockTeachingState == .completed else {
            // Nobody can read it again, so Ramble goes on without it, as RULE.md says.
            state.stopVoiceLockTeaching()
            print("READ \(job.person) \(name) sample REFUSED, read without it: \(heard)")
            return
        }
        samples.append(name)
        let left = max(0, ContinuousClock.now.duration(to: end) / .seconds(1) - 5)
        print("READ \(job.person) \(name) sample taken, \(Int(left)) of \(Int(tape.seconds)) seconds weren't needed")
    }

    // MARK: A take

    private func line(for take: WhisperTakes.Take) async throws -> Line {
        let tape = try Tape(takes.sound(of: take))
        if job.row == .ramble {
            guard let film = take.film else { throw Trouble("Take \(take.id) has no film.") }
            tape.film = try await Film(film.file, began: film.began, pictures: film.pictures)
        }
        onStage.now = tape
        state.lastLips = nil
        aim.hasAimed.now = false
        let known = Set(state.history.map(\.id)), pasted = await field.insertedTexts.count, told = await window.notices.count

        key.onPress?()
        try await wait(for: "the microphones") { tape.began.now != nil }
        try await wait(for: "the end of take \(take.id)") { tape.isOver.now }
        guard state.dictationState == .listening else { throw Trouble("Ramble stopped listening in take \(take.id).") }
        let released = ContinuousClock.now
        key.onRelease?()
        try await wait(for: "the words of take \(take.id)") { state.dictationState == .idle }
        let seconds = released.duration(to: .now) / .seconds(1)
        // The person looks at the next sentence, and Ramble ends what it does beside the words.
        try await Task.sleep(for: .seconds(3))

        guard tape.film?.isBroken != true else { throw Trouble("The film of take \(take.id) broke off while it played.") }
        let held = state.history.filter { !known.contains($0.id) && $0.isHeldForReview }
        return await Line(
            person: takes.number, take: take.id, at: take.at, kind: take.kind.rawValue, room: take.room, row: job.row,
            text: field.insertedTexts.dropFirst(pasted).joined(separator: " "),
            waited: held.map(\.text).joined(separator: " "), why: held.first?.holdReason?.rawValue,
            samples: samples, aimed: aim.hasAimed.now,
            lips: state.lastLips.map {
                .init(used: [.hadASay, .onlyLips].contains($0.outcome), outcome: $0.outcome.rawValue, face: $0.facePercent, pictures: $0.pictures)
            },
            notices: window.notices.dropFirst(told).map(\.topic.rawValue), seconds: (seconds * 100).rounded() / 100,
            version: job.version, build: job.build, commit: job.commit, models: models
        )
    }

    private func write(_ line: Line) throws {
        let json = JSONEncoder()
        json.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let file = try FileHandle(forWritingTo: job.out)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: json.encode(line) + Data("\n".utf8))
        // Never a word: who, which take, and how it went.
        print("READ \(line.person) \(line.row.rawValue) \(line.at) \(line.kind) aimed=\(line.aimed) lips=\(line.lips?.outcome ?? "shut") notices=\(line.notices.joined(separator: ","))")
    }

    private func wait(for what: String, until isThere: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(120)
        while !isThere() {
            guard .now < end else { throw Trouble("Waited two minutes for \(what).") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

// MARK: - The microphones and the camera

/// What plays when the app opens its microphones or its camera.
private let onStage = Held<Tape?>(nil)

/// One value that several threads look at.
final class Held<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }

    var now: Value {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// A recording of the three microphones. It runs once, in its own time, from the moment they are started.
final class Tape: @unchecked Sendable {
    /// What a microphone of a Mac hands over at once: 11 thousandths of a second.
    private static let step = 512
    private static let rate = 48_000.0

    /// As Core Audio describes them.
    static let format: AVAudioFormat = {
        let frame = UInt32(3 * MemoryLayout<Float>.size)
        return CaptureInputs.format(of: AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: frame, mFramesPerPacket: 1, mBytesPerFrame: frame, mChannelsPerFrame: 3, mBitsPerChannel: 32, mReserved: 0
        ))!
    }()

    var film: Film?
    let seconds: Double
    private let sound: [Float]
    /// When its first sound was caught, by the Mac's clock.
    let began = Held<UInt64?>(nil)
    let isOver = Held(false)
    let isStopped = Held(false)

    init(_ sound: [Float]) {
        self.sound = sound
        seconds = Double(sound.count / 3) / Self.rate
    }

    func play(_ hear: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        // Nobody hears a recording twice.
        guard began.now == nil else { return }
        let origin = mach_absolute_time()
        began.now = origin
        let thread = Thread { [self] in
            for first in stride(from: 0, to: sound.count / 3, by: Self.step) {
                let count = min(Self.step, sound.count / 3 - first)
                mach_wait_until(origin + AVAudioTime.hostTime(forSeconds: Double(first + count) / Self.rate))
                guard !isStopped.now else { return }
                let block = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(count))!
                block.frameLength = AVAudioFrameCount(count)
                sound.withUnsafeBufferPointer { block.floatChannelData![0].update(from: $0.baseAddress! + 3 * first, count: 3 * count) }
                hear(block, AVAudioTime(hostTime: origin + AVAudioTime.hostTime(forSeconds: Double(first) / Self.rate)))
            }
            isOver.now = true
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}

/// The MacBook's three microphones, as `MicrophoneCapture` opens them.
final class TapeInput: ThreeMicTaggedCaptureInput, @unchecked Sendable {
    let format = Tape.format
    let kind: MicrophoneKind = .builtIn
    let threeMicDeviceUID: String? = Desk.microphone
    private let tape: Tape
    private var hear: CaptureHandler?

    init(_ tape: Tape) { self.tape = tape }

    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? { nil }
    func install(_ handler: @escaping CaptureHandler, onLost _: @escaping @Sendable () -> Void) { hear = handler }
    func start() throws { if let hear { tape.play(hear) } }
    func stop() { tape.isStopped.now = true }
}

/// The app's lesson asks for a microphone by this name. In this bundle it finds this one before
/// the one of `DictationAudio`, so the lesson is the app's, line by line, and hears the recording.
final class LessonMicrophone: @unchecked Sendable {
    /// `Desk` lays the recording here first.
    private let tape: Tape?

    init(preferredInputDeviceID _: AudioDeviceID?) { tape = onStage.now }

    /// As `MicrophoneAudioSource` hears the MacBook while it has three microphones: the first one, made louder.
    func start(onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void) async throws {
        guard let tape, let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: MicrophoneAudioSource.sampleRate, channels: 1, interleaved: false
        ) else { throw Trouble("No recording for the lesson.") }
        let converter = try UncheckedBox(MicrophoneCapture.converter(from: Tape.format, to: target) { AVAudioConverter(from: $0, to: $1) })
        tape.play { block, _ in
            guard let samples = try? MicrophoneCapture.extractSamples(from: block, using: converter.value, target: target) else { return }
            onBlock(MeetingAudioBlock(hostNanoseconds: nil, samples: samples.map(ThreeMicSettings.raised), inputUID: Desk.microphone))
        }
    }

    func stop() { tape?.isStopped.now = true }
}

/// The film of a take, and when its first picture was taken: so many seconds after the first sound.
final class Film: @unchecked Sendable {
    private let began: Double
    private let reader: AVAssetReader
    private let pictures: AVAssetReaderTrackOutput

    /// A film that ends early looks like a face that left, and nobody would notice. So all of it is
    /// decoded once before the take plays, and has to give every picture that the recorder counted.
    init(_ file: URL, began: Double, pictures counted: Int) async throws {
        self.began = began
        let (trial, all) = try await Self.open(file)
        var seen = 0
        while let sample = all.copyNextSampleBuffer() { seen += CMSampleBufferGetImageBuffer(sample) == nil ? 0 : 1 }
        guard trial.status == .completed, seen >= counted else { throw Trouble("\(file.lastPathComponent) gives \(seen) of \(counted) pictures.") }
        (reader, pictures) = try await Self.open(file)
    }

    private static func open(_ file: URL) async throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let film = AVURLAsset(url: file)
        guard let track = try await film.loadTracks(withMediaType: .video).first else { throw Trouble("No picture in \(file.lastPathComponent).") }
        let reader = try AVAssetReader(asset: film)
        // The kind of picture that the app asks of its camera.
        let pictures = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        reader.add(pictures)
        guard reader.startReading() else { throw reader.error ?? Trouble("\(file.lastPathComponent) can't be read.") }
        return (reader, pictures)
    }

    /// The decoder gave up. At the end of the film, or when the key came up before it, it didn't.
    var isBroken: Bool { reader.status == .failed }

    /// The next picture, and how long after the first sound it was taken.
    func next() -> (picture: CVPixelBuffer, at: Double)? {
        while let sample = pictures.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            return (picture, began + CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        return nil
    }
}

/// The MacBook's camera, as `LipCameraCapture` opens it.
struct FilmCamera: LipCameraHardwareBackend {
    func isAuthorized() -> Bool { true }

    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue, isWanted: () -> Bool
    ) -> (cameraUID: String, stop: @Sendable () -> Void)? {
        guard let tape = onStage.now, let film = tape.film, isWanted(), let delegate = delegate as? LipCameraCapture.FrameDelegate else { return nil }
        let eye = UncheckedBox(delegate)
        let opens = LipMonotonicClock.seconds() + Desk.untilTheCameraSees
        let isOff = Held(false), isBusy = Held(false)
        let thread = Thread {
            while tape.began.now == nil, !isOff.now { usleep(500) }
            guard let origin = tape.began.now else { return }
            let firstSound = LipMonotonicClock.seconds(forHostTime: origin)
            while let (image, at) = film.next(), !isOff.now {
                let time = firstSound + at
                Thread.sleep(forTimeInterval: max(0, time - LipMonotonicClock.seconds()))
                // Before the camera was open, or while the app still looks at the last one: a camera drops it, too.
                guard time >= opens, !isBusy.now else { continue }
                isBusy.now = true
                let picture = UncheckedBox(image)
                queue.async {
                    eye.value.processPixelBuffer(picture.value, timestampSeconds: time)
                    isBusy.now = false
                }
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
        return ("film", { isOff.now = true })
    }
}

/// The app's own way to aim, and a note that it did.
struct WatchedAim: ThreeMicCaptureProvider {
    let hasAimed = Held(false)
    private let aim: OreThreeMicProvider
    init(_ aim: OreThreeMicProvider) { self.aim = aim }

    /// Told of every take that was aimed, and of no other.
    func heard(_ samples: [Float], signs: [AimSigns]) {
        hasAimed.now = true
        aim.heard(samples, signs: signs)
    }

    func isEnabled() -> Bool { aim.isEnabled() }
    func isWhisperOwnerEnabled() -> Bool { aim.isWhisperOwnerEnabled() }
    func wantsThreeMicrophones() -> Bool { aim.wantsThreeMicrophones() }
    func joinMode() -> ThreeMicJoinMode { aim.joinMode() }
    func registerRawAudioDiscard(for session: DictationSessionID, _ discard: @escaping @Sendable () -> Void) {
        aim.registerRawAudioDiscard(for: session, discard)
    }
    func unregisterRawAudioDiscard(for session: DictationSessionID) { aim.unregisterRawAudioDiscard(for: session) }
    func openSession(sampleRate: Int, channels: Int) -> (any ThreeMicSession)? { aim.openSession(sampleRate: sampleRate, channels: channels) }
    func openLiveSession(sampleRate: Int, channels: Int) -> (any ThreeMicLiveSession)? {
        aim.openLiveSession(sampleRate: sampleRate, channels: channels)
    }
    func voiceLockMarks(samples16k: [Float], deviceUID: String?) async -> ThreeMicMarks? {
        await aim.voiceLockMarks(samples16k: samples16k, deviceUID: deviceUID)
    }
    func registerLiveMarkConsumer(for session: DictationSessionID, _ consumer: @escaping @Sendable (_ firstStep: Int, _ fddt: [Float]) -> Void) {
        aim.registerLiveMarkConsumer(for: session, consumer)
    }
    func unregisterLiveMarkConsumer(for session: DictationSessionID) { aim.unregisterLiveMarkConsumer(for: session) }
}

/// Every model is here before anything begins.
struct NoDownloads: ModelDownloading {
    func download(from _: URL, expectedBytes _: Int64, onProgress _: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        throw Trouble("Nothing is downloaded here.")
    }
    func removeAbandoned() {}
}
