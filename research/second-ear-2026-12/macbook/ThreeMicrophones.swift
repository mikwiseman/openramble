// A small test app: the same sentences with today's sound and with the
// MacBook's three microphones, in noise, with the camera watching the lips.
// It only records. count.py counts.
//
//   ./build.sh            builds "Three Microphones.app"
//   THREE_PRETEND=1 …     walks through it without microphone and camera
//
// Everything stays in ~/.openramble/three-mics/takes on this Mac. The app has
// no network code.
import AVFoundation
import CoreAudio
import SwiftUI

// MARK: - What is read

struct Sentence: Codable, Sendable {
    let id: String
    let language: String
    let text: String
}

let voiceSample = """
    This is my normal voice. I sit at my table and talk to my Mac the way I do it every day. \
    I tell it what I think, what I want to change and what should happen next. \
    Sometimes I stop for a moment, look out of the window, and then I go on talking.
    """

let sentences: [Sentence] = [
    ("en", "Let's move the meeting to Thursday afternoon, because the morning is already full of calls."),
    ("ru", "Мне кажется, кнопка должна быть крупнее и стоять ближе к нижнему краю экрана."),
    ("en", "Please write a short answer to this letter and thank them for their patience."),
    ("ru", "Вторая версия работает быстрее, но цвета кажутся мне слишком яркими."),
    ("en", "Can you check why the list jumps when I open a new window in the evening?"),
    ("ru", "Нам нужны хорошие картинки для главной страницы, и на них должны быть живые люди."),
    ("en", "Remember to buy coffee, bread and something sweet on the way home tonight."),
    ("ru", "Если проверка опять не пройдёт, пришли мне последние строки и пока ничего не меняй."),
    ("en", "My idea is simple, people should talk and the right words should just appear."),
    ("ru", "Возьми старый план, сократи его вдвое и поставь самое важное в начало."),
    ("en", "I think the button should be bigger and sit closer to the bottom of the screen."),
    ("ru", "Давай перенесём встречу на четверг, потому что утром у меня уже много звонков."),
    ("en", "The second version feels faster, but the colours look a little too bright for me."),
    ("ru", "Напиши короткий ответ на это письмо и поблагодари их за терпение."),
    ("en", "We need better pictures for the front page, and some of them should show people at work."),
    ("ru", "Не забудь купить кофе, хлеб и что-нибудь сладкое по дороге домой."),
    ("en", "If the test fails again, send me the last lines and stop before changing anything else."),
    ("ru", "Моя мысль простая: человек говорит, а правильные слова сами появляются на экране."),
    ("en", "Take the old plan, make it half as long, and put the most important part first."),
    ("ru", "Посмотри, почему список прыгает, когда я вечером открываю новое окно."),
    ("en", "Send the pictures to my brother and tell him that we will be a little late."),
    ("en", "Nobody reads a long page, so please keep only the parts that people really need."),
    ("en", "Before you start, look at the notes from last week and tell me what is missing."),
    ("en", "The song in the video is too loud, and nobody can hear what she is saying."),
    ("en", "Let's try both ways for a few days and then keep the one that feels better."),
    ("en", "Put a small light next to the name, so people see that somebody is there."),
    ("en", "He asked for a quiet table near the window, but the whole place was full."),
    ("en", "Write down every question they had and answer the hard ones first."),
    ("en", "The train leaves before breakfast, so we should pack our bags in the evening."),
    ("en", "If you are not sure what I mean, ask me before you build the whole thing."),
].enumerated().map { Sentence(id: String(format: "%02d", $0.offset + 1), language: $0.element.0, text: $0.element.1) }

/// For the whispering round (build.sh OUT whispers): ten to whisper, ten more if ever needed, six for the lips alone.
let quietSentences: [Sentence] = [
    "Can you send me the notes from yesterday's call before I leave the office?",
    "Anna will be at the airport at seven, so please book a taxi for her.",
    "I'd like to change the title of the second chapter to something shorter.",
    "There are fourteen people on the list, but only nine of them have answered.",
    "Ask Peter if the new keyboard has arrived and where he has put the box.",
    "The kitchen light is broken again, so please call somebody to look at it.",
    "Let's keep the blue one and throw away the other three before Monday.",
    "My phone is almost empty, so I will call you when I'm back home.",
    "Write to Maria that the contract is fine and that we can sign it tomorrow.",
    "We spent two hundred and fifty euros on tickets, and the hotel was free.",
    "What was the name of that small restaurant behind the old bridge?",
    "Please make the text on the last page a little darker and much easier to read.",
    "I forgot my umbrella on the bus, and now it is raining even harder.",
    "The baby is finally sleeping, so please don't ring the bell when you come.",
    "Open the file from Thomas and check if the numbers on page six are right.",
    "She wants to learn the piano, but she has never had enough time for it.",
    "Tell the team that the release moves to Friday because of two small mistakes.",
    "How long does the soup have to cook if I put the potatoes in first?",
    "My flight to Lisbon leaves at half past ten from the second terminal.",
    "Let's not talk about money today, we should first agree on what we build.",
    "Could you close the window, it is getting really cold in here.",
    "I need five more minutes and then we can go for a walk.",
    "Put the book back on the shelf next to the green lamp.",
    "Please don't tell David about the party until I have talked to him.",
    "The doctor said that I should sleep more and drink less coffee.",
    "We met twelve years ago on a beach in the south of Italy.",
].enumerated().map { Sentence(id: String($0.offset + 31), language: "en", text: $0.element) }

enum Kind: String, Codable, Sendable {
    case aloud, whispered, lips, covered, away, silent
}

/// One sentence, read once.
struct Item: Sendable {
    var sentence: Sentence
    var kind: Kind
    var way: Way
    var round = 1
    /// Apple's cleaning is off while the three microphones listen: its path is then today's sound at the same moment.
    var bypass = true
    /// What the page says, if it isn't the sentence.
    var page: String?
    /// Goes on by itself after so many seconds.
    var seconds: Double?

    private static func first(_ count: Int, _ language: String, _ kind: Kind) -> [Item] {
        sentences.filter { $0.language == language }.prefix(count).map { Item(sentence: $0, kind: kind, way: .today) }
    }

    /// In quiet: some sentences whispered, then the English ones with the lips alone.
    static let quiet = first(4, "en", .whispered) + first(2, "ru", .whispered) + first(4, "en", .lips)

    /// In noise: twelve English and eight Russian sentences, three and two in turn. Each is read twice, once each way,
    /// directly after each other, so that voice, pace and noise are alike.
    /// By its place within its language, every other sentence begins with today's sound, and every other pair of sentences has Apple's cleaning off.
    static let loud: [Item] = {
        let english = sentences.filter { $0.language == "en" }.suffix(12), russian = sentences.filter { $0.language == "ru" }.prefix(8)
        let mixed = (0 ..< 4).flatMap { english.dropFirst($0 * 3).prefix(3) + russian.dropFirst($0 * 2).prefix(2) }
        var places: [String: Int] = [:]
        return mixed.flatMap { sentence in
            let place = places[sentence.language, default: 0]
            places[sentence.language] = place + 1
            let ways: [Way] = place % 2 == 0 ? [.today, .three] : [.three, .today]
            return ways.enumerated().map { Item(sentence: sentence, kind: .aloud, way: $1, round: $0 + 1, bypass: place / 2 % 2 == 0) }
        }
    }()

    /// For the camera, still in noise: a mouth that is covered, and a face that looks away.
    static let camera = first(1, "en", .covered) + [
        Item(sentence: Sentence(id: "count-ru", language: "ru", text: "один два три четыре пять шесть семь восемь девять десять"), kind: .away, way: .today,
             page: "Look away from the Mac, to the window, and count aloud in Russian from one to ten"),
    ]

    /// An extra round of four minutes after a session in which the noise was off for some sentences: only these, with the order and the cleaning
    /// they had, and with that session's voice sample. The one of 24 December: ("2026-12-24-112542", ["08", "10", "12", "14", "16", "25", "26", "27", "28", "29", "30"]).
    static let again: (session: String, sentences: Set<String>)? = nil

    /// The whispering round: all of it in quiet, and at the end a face that moves without saying anything.
    static let whispering = Bundle.main.object(forInfoDictionaryKey: "Reading") as? String == "whispers"
    static let whispers: [Item] = whispered
        + quietSentences.dropFirst(20).map { Item(sentence: $0, kind: .lips, way: .today) }
        + [("smile", "Say nothing. Smile and look around until the next page comes"), ("chew", "Say nothing. Chew or drink something until the next page comes")].map {
            Item(sentence: Sentence(id: $0.0, language: "en", text: ""), kind: .silent, way: .today, page: $0.1, seconds: 15)
        }

    /// Ten sentences, each whispered twice, once each way: Apple may take a whisper for noise in today's sound. Every other sentence begins with today's.
    private static let whispered: [Item] = quietSentences.prefix(10).enumerated().flatMap { place, sentence -> [Item] in
        let ways: [Way] = place % 2 == 0 ? [.today, .three] : [.three, .today]
        return ways.enumerated().map { Item(sentence: sentence, kind: .whispered, way: $1, round: $0 + 1) }
    }

    static let all = whispering ? whispers : again.map { again in loud.filter { again.sentences.contains($0.sentence.id) } } ?? quiet + loud + camera
    /// The first sentence in noise, if there is one.
    static let firstLoud: Int? = whispering ? nil : again == nil ? quiet.count : 0
}

// MARK: - The microphones

enum Way: String, Codable, Sendable {
    /// One channel, as Ramble hears today.
    case today
    /// The three microphones one by one, and Apple's own cleaned sound beside them.
    case three
}

struct Problem: Error {
    let words: String
}

func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func format(of device: AudioDeviceID) -> AudioStreamBasicDescription? {
    var description = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var stream = address(kAudioDevicePropertyStreamFormat, kAudioDevicePropertyScopeInput)
    guard AudioObjectGetPropertyData(device, &stream, 0, nil, &size, &description) == noErr,
          description.mChannelsPerFrame > 0 else { return nil }
    return description
}

func builtInMicrophone() -> AudioDeviceID? {
    var list = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return nil }
    var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &devices) == noErr else { return nil }
    return devices.first { device in
        var transport: UInt32 = 0
        var length = UInt32(MemoryLayout<UInt32>.size)
        var kind = address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        guard AudioObjectGetPropertyData(device, &kind, 0, nil, &length, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBuiltIn && format(of: device) != nil
    }
}

func defaultInput() -> AudioDeviceID? {
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var which = address(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal)
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyData(system, &which, 0, nil, &size, &device) == noErr else { return nil }
    return device
}

/// What an audio thread hears, one array for each channel.
final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var sounds: [[Float]] = []
    private var changed = false
    private var began: Double?

    /// Also forgets how many channels there were: the next sound says it anew.
    func clear() { lock.withLock { sounds = []; changed = false; began = nil } }
    var all: [[Float]] { lock.withLock { sounds } }
    /// The number of channels changed on the way, and sound was left out.
    var broken: Bool { lock.withLock { changed } }
    /// When the first sample was heard, in seconds of the Mac's own clock.
    var start: Double? { lock.withLock { began } }

    /// Every channel of every stream of the device.
    func add(_ list: UnsafePointer<AudioBufferList>, at time: UInt64) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        lock.withLock {
            let count = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
            if sounds.isEmpty { sounds = Array(repeating: [], count: count) }
            guard sounds.count == count else { changed = true; return }
            if began == nil { began = AVAudioTime.seconds(forHostTime: time) }
            var first = 0
            for buffer in buffers {
                let channels = Int(buffer.mNumberChannels)
                defer { first += channels }
                guard channels > 0, let data = buffer.mData else { continue }
                let samples = data.assumingMemoryBound(to: Float.self)
                let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
                for channel in 0 ..< channels {
                    for frame in 0 ..< frames { sounds[first + channel].append(samples[frame * channels + channel]) }
                }
            }
        }
    }

    /// The first channel of an engine's buffer.
    func add(_ buffer: AVAudioPCMBuffer, at time: UInt64) {
        guard let data = buffer.floatChannelData else { return }
        let step = buffer.stride
        lock.withLock {
            if sounds.isEmpty { sounds = [[]] }
            if began == nil { began = AVAudioTime.seconds(forHostTime: time) }
            for frame in 0 ..< Int(buffer.frameLength) { sounds[0].append(data[0][frame * step]) }
        }
    }
}

struct Take {
    var channels: [[Float]]
    var rate: Double
    var apple: [Float]
    var appleRate: Double
    /// All of it is there: one channel today, several with the three microphones.
    var whole: Bool
    /// Apple's cleaning was off, as macOS says after the take. Nothing for today's sound.
    var bypassed: Bool?
    var start: Double?
    var appleStart: Double?
}

@MainActor
final class Microphones {
    nonisolated static let pretend = ProcessInfo.processInfo.environment["THREE_PRETEND"] != nil
    nonisolated static let pretendGo = pretend && ProcessInfo.processInfo.environment["THREE_PRETEND_GO"] == "1"

    private var device = AudioDeviceID(0)
    private var proc: AudioDeviceIOProcID?
    private var engine: AVAudioEngine?
    private var rate = 48_000.0
    private var appleRate = 48_000.0
    private var began = 0.0
    private var pretendOrigin: Double?
    private var pretendSound: (sound: [Float], rate: Double)?
    private let heard = Heard()
    private let apple = Heard()
    private(set) var way: Way?
    /// macOS gives the three microphones with Apple's cleaning off too. Found out once, at Start.
    private(set) var canBypass = true
    /// What was asked for.
    private var bypass = true
    /// What macOS says.
    private var bypassed: Bool { Self.pretend ? bypass : engine?.inputNode.isVoiceProcessingBypassed ?? false }

    func ready() async throws {
        if Self.pretend {
            try loadPretendSound()
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Problem(words: "Please allow the microphone in System Settings, Privacy & Security, Microphone. Then open this app again.")
        }
        guard let found = builtInMicrophone() else { throw Problem(words: "This Mac has no built-in microphone.") }
        guard defaultInput() == found else {
            throw Problem(words: "Please choose the MacBook's own microphone in System Settings, Sound, Input. Then open this app again.")
        }
        device = found
    }

    /// There and back once, so that a Mac that can't do it says so before anything is read.
    func thereAndBack() async throws {
        do {
            try await turn(to: .three)
            try await hearAll()
        } catch {
            stop()
            canBypass = false
            try await turn(to: .three)
            try await hearAll()
        }
        try await turn(to: .today)
    }

    /// Each of the three gives sound without a hole, and Apple's path does what was asked of it.
    private func hearAll() async throws {
        if Self.pretend { return }
        begin()
        try await Task.sleep(for: .milliseconds(700))
        let take = finish()
        guard take.whole, take.bypassed == bypass, !take.apple.isEmpty,
              (take.channels + (bypass ? [take.apple] : [])).allSatisfy({ $0.contains { $0 != 0 } }),
              Double(take.channels[0].count) / take.rate > 0.5 else {
            throw Problem(words: "macOS did not give the three microphones.")
        }
    }

    func turn(to next: Way, bypass wanted: Bool = true) async throws {
        let wanted = wanted && canBypass
        guard way != next || next == .three && wanted != bypass else { return }
        stop()
        bypass = wanted
        if !Self.pretend {
            if next == .three { try startVoiceProcessing() }
            try await waitForChannels(next)
            try listen()
        }
        way = next
        try await Task.sleep(for: .milliseconds(300))
    }

    func begin() {
        let now = CMClockGetHostTimeClock().time.seconds
        began = now
        if pretendOrigin == nil { pretendOrigin = now }
        heard.clear()
        apple.clear()
    }

    func finish() -> Take {
        if Self.pretend { return pretended() }
        let channels = heard.all
        return Take(channels: channels, rate: rate, apple: way == .three ? apple.all.first ?? [] : [], appleRate: appleRate,
                    whole: !heard.broken && !channels.isEmpty && (channels.count > 1) == (way == .three),
                    bypassed: way == .three ? bypassed : nil, start: heard.start, appleStart: apple.start)
    }

    func stop() {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
        engine = nil
        heard.clear()
        apple.clear()
        way = nil
    }

    private func startVoiceProcessing() throws {
        let engine = AVAudioEngine()
        self.engine = engine
        try engine.inputNode.setVoiceProcessingEnabled(true)
        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        let apple = apple
        engine.inputNode.installTap(onBus: 0, bufferSize: 4_800, format: nil) { @Sendable buffer, time in
            apple.add(buffer, at: time.hostTime)
        }
        engine.prepare()
        // With Apple's cleaning off, what is left may be today's sound, heard at the same moment as the three.
        engine.inputNode.isVoiceProcessingBypassed = bypass
        try engine.start()
        appleRate = engine.inputNode.outputFormat(forBus: 0).sampleRate
    }

    private func waitForChannels(_ next: Way) async throws {
        for _ in 0 ..< 80 {
            if let now = format(of: device), (now.mChannelsPerFrame > 1) == (next == .three) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Problem(words: next == .three
            ? "macOS did not give the three microphones."
            : "Another app holds the microphone in call mode. Please close calls and open this app again.")
    }

    private func listen() throws {
        guard let shape = format(of: device), shape.mFormatFlags & kAudioFormatFlagIsFloat != 0, shape.mBitsPerChannel == 32 else {
            throw Problem(words: "The microphone speaks a format this test does not know.")
        }
        rate = shape.mSampleRate
        let heard = heard
        var made: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&made, device, nil, { @Sendable _, input, time, _, _ in heard.add(input, at: time.pointee.mHostTime) }) == noErr,
              let made, AudioDeviceStart(device, made) == noErr else {
            throw Problem(words: "Could not listen to the microphone.")
        }
        proc = made
    }

    /// A sound file in place of the microphone, heard as if it had begun with the first take.
    private func loadPretendSound() throws {
        guard let path = ProcessInfo.processInfo.environment["THREE_PRETEND_SOUND"], !path.isEmpty else { return }
        let url = path.hasPrefix("/")
            ? URL(filePath: path)
            : URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory).appending(path: path)
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw Problem(words: "Could not read pretend sound file: \(path)")
        }
        var samples: [Float] = []
        if file.length > 0 { samples.reserveCapacity(Int(file.length)) }
        guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            throw Problem(words: "Could not read pretend sound file: \(path)")
        }
        while file.framePosition < file.length {
            chunk.frameLength = 0
            try file.read(into: chunk)
            let frames = Int(chunk.frameLength)
            if frames == 0 { break }
            guard let data = chunk.floatChannelData else {
                throw Problem(words: "Could not read pretend sound file: \(path)")
            }
            samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: frames))
        }
        guard !samples.isEmpty else { throw Problem(words: "Pretend sound file is empty: \(path)") }
        pretendSound = (samples, file.processingFormat.sampleRate)
    }

    private func pretended() -> Take {
        let now = CMClockGetHostTimeClock().time.seconds
        let long = max(now - began, 0)
        if let (sound, rate) = pretendSound, let origin = pretendOrigin {
            let first = min(max(Int(((began - origin) * rate).rounded()), 0), sound.count)
            let end = min(max(Int(((now - origin) * rate).rounded()), first), sound.count)
            let piece = Array(sound[first ..< end])
            return Take(channels: Array(repeating: piece, count: way == .three ? 3 : 1), rate: rate, apple: way == .three ? piece : [], appleRate: rate, whole: !piece.isEmpty,
                        bypassed: way == .three ? bypassed : nil, start: began, appleStart: way == .three ? began : nil)
        }
        let frames = Int(long * rate)
        let noise = { (0 ..< frames).map { _ in Float.random(in: -0.01 ... 0.01) } }
        return Take(channels: (0 ..< (way == .three ? 3 : 1)).map { _ in noise() }, rate: rate, apple: way == .three ? noise() : [], appleRate: rate, whole: true,
                    bypassed: way == .three ? bypassed : nil, start: began, appleStart: way == .three ? began : nil)
    }
}

// MARK: - The camera

/// Films one take at a time, and knows when each picture was taken.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "camera")
    private let output = AVCaptureVideoDataOutput()
    // Only on the queue.
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var times: [Double] = []
    private var started = false
    private var pretender: DispatchSourceTimer?

    func ready() async throws {
        if Microphones.pretend { return pretend() }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw Problem(words: "Please allow the camera in System Settings, Privacy & Security, Camera. Then open this app again.")
        }
        guard let camera = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices.first else {
            throw Problem(words: "This Mac has no built-in camera.")
        }
        // Nothing may bend or smear the mouth.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
        let backgroundReplacement: Bool
        if #available(macOS 15.0, *) { backgroundReplacement = AVCaptureDevice.isBackgroundReplacementEnabled } else { backgroundReplacement = false }
        guard !AVCaptureDevice.isPortraitEffectEnabled, !AVCaptureDevice.isStudioLightEnabled, !backgroundReplacement else {
            throw Problem(words: "Please switch off Portrait, Studio Light and Background in the green camera menu at the top of the screen. Then open this app again.")
        }
        session.beginConfiguration()
        let eye = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(eye), session.canAddOutput(output) else { throw Problem(words: "The camera is not free.") }
        session.addInput(eye)
        session.addOutput(output)
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = false
        output.setSampleBufferDelegate(self, queue: queue)
        if let line = output.connection(with: .video), line.isVideoMirroringSupported {
            line.automaticallyAdjustsVideoMirroring = false
            line.isVideoMirrored = false
        }
        session.commitConfiguration()
        let rate = CMTime(value: 1, timescale: 30)
        if camera.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameDuration <= rate && rate <= $0.maxFrameDuration }) {
            try camera.lockForConfiguration()
            camera.activeVideoMinFrameDuration = rate
            camera.activeVideoMaxFrameDuration = rate
            camera.unlockForConfiguration()
        }
        await withCheckedContinuation { done in queue.async { [self] in session.startRunning(); done.resume() } }
        guard session.isRunning else { throw Problem(words: "The camera did not start.") }
    }

    /// Starts a film, and throws away one that is still running. Comes back when its first pictures are there,
    /// so that every sound that is kept from now on is younger than they are, also in the tenth of a second Apple's path waits.
    func begin(_ url: URL) async throws {
        try start(url)
        for _ in 0 ..< 150 {
            if queue.sync(execute: { times.count }) >= 5 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Problem(words: "The camera gives no pictures. Please open this app again.")
    }

    private func start(_ url: URL) throws {
        try queue.sync {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000, AVVideoExpectedSourceFrameRateKey: 30],
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            guard writer.startWriting() else { throw Problem(words: "The film could not be started.") }
            (self.writer, self.input, times, started) = (writer, input, [], false)
        }
    }

    /// Ends the film. The times of its pictures, in seconds of the Mac's own clock.
    func finish() async throws -> [Double] {
        let (writer, input, times) = queue.sync {
            defer { (self.writer, self.input) = (nil, nil) }
            return (self.writer, self.input, self.times)
        }
        guard let writer, let input, !times.isEmpty else { throw Problem(words: "The camera gave no pictures. Please open this app again.") }
        if writer.status == .writing {
            input.markAsFinished()
            await writer.finishWriting()
        }
        guard writer.status == .completed else { throw Problem(words: "The film could not be saved.") }
        return times
    }

    func stop() {
        queue.async { [self] in
            writer?.cancelWriting()
            (writer, input) = (nil, nil)
            pretender?.cancel()
            session.stopRunning()
        }
    }

    /// Grey pictures instead of a camera, for a walk without one.
    private func pretend() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [self] in
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
            let clock = CMClockGetHostTimeClock()
            guard let pixels, let shape = try? CMVideoFormatDescription(imageBuffer: pixels),
                  let picture = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: shape, sampleTiming: CMSampleTimingInfo(
                      duration: .invalid, presentationTimeStamp: clock.time, decodeTimeStamp: .invalid)) else { return }
            add(picture, on: clock)
        }
        timer.resume()
        queue.sync { pretender = timer }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput picture: CMSampleBuffer, from connection: AVCaptureConnection) {
        add(picture, on: session.synchronizationClock ?? CMClockGetHostTimeClock())
    }

    private func add(_ picture: CMSampleBuffer, on clock: CMClock) {
        guard let writer, let input, writer.status == .writing else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(picture)
        // Only once: a second start would end the app.
        if !started { writer.startSession(atSourceTime: time); started = true }
        guard input.isReadyForMoreMediaData, input.append(picture) else { return }
        times.append(CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock()).seconds)
    }
}

struct Mirror: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

// MARK: - Loudness and files

/// Loudness in dB: of the speech in a sound, or of all of it.
func loudness(_ sound: [Float], rate: Double, speechOnly: Bool) -> Double {
    let size = max(Int(rate / 20), 1)
    let powers = stride(from: 0, to: max(sound.count - size, 0), by: size).map { start -> Double in
        var sum = 0.0
        for index in start ..< start + size { sum += Double(sound[index] * sound[index]) }
        return sum / Double(size)
    }.sorted()
    guard !powers.isEmpty else { return -140 }
    let floor = speechOnly ? powers[min(powers.count * 95 / 100, powers.count - 1)] / 30 : 0
    let kept = powers.filter { $0 >= floor }
    return 10 * log10(max(kept.reduce(0, +) / Double(max(kept.count, 1)), 1e-14))
}

/// A plain WAV of 32-bit floats, channels side by side.
func write(_ channels: [[Float]], rate: Double, to url: URL) throws {
    let frames = channels.map(\.count).min() ?? 0
    guard frames > 0 else { throw Problem(words: "Nothing was heard. Please open this app again.") }
    var samples = [Float]()
    samples.reserveCapacity(frames * channels.count)
    for frame in 0 ..< frames { for channel in channels { samples.append(channel[frame]) } }
    let body = samples.withUnsafeBytes { Data($0) }
    var file = Data()
    func put(_ text: String) { file.append(contentsOf: text.utf8) }
    func put32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { file.append(contentsOf: $0) } }
    func put16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { file.append(contentsOf: $0) } }
    put("RIFF"); put32(36 + body.count); put("WAVEfmt "); put32(16); put16(3); put16(channels.count)
    put32(Int(rate)); put32(Int(rate) * channels.count * 4); put16(channels.count * 4); put16(32)
    put("data"); put32(body.count)
    file.append(body)
    try file.write(to: url, options: .atomic)
}

struct Row: Codable {
    var id: String
    var kind: Kind
    var language: String
    var text: String
    var way: Way
    var round: Int
    var file: String
    /// When the first sample of the file was heard. All times are seconds of the Mac's own clock.
    var start: Double?
    /// Apple's sound, heard at the same moment as the three microphones.
    var apple: String?
    var appleStart: Double?
    /// Apple's cleaning was off, as macOS said after the take.
    var bypassed: Bool?
    var film: String?
    /// When each picture of the film was taken.
    var pictures: [Double]?
}

struct Session: Codable {
    var version = 2
    var pretend: Bool
    /// Apple's cleaning could be off. If not, macOS gave the three microphones only with it.
    var bypassed = true
    var system: String
    var sample: String
    var speechLevel: Double
    /// The voice and the room of the practice sentence, both in noise.
    var raisedLevel: Double
    var noiseLevel: Double
    var rows: [Row]
}

// MARK: - The walk through

@MainActor
@Observable
final class Walk {
    enum Step: Equatable {
        case welcome
        case camera
        case sample
        case reading(Int)
        case noise
        case practice
        case hush
        case done
        case problem(String)
    }

    private(set) var step = Step.welcome
    /// The microphones listen and the words can be read.
    private(set) var listening = false
    private(set) var noise: Double?
    /// The practice sentence stood too far over the noise.
    private(set) var tooQuiet = false
    /// How often the sentence on the page was asked for again, because the noise was off.
    private(set) var asked = 0
    /// How loud the noise alone was, each way.
    private var rooms: [Way: Double] = [:]
    let camera = Camera()

    private var session = Session(
        pretend: Microphones.pretend, system: ProcessInfo.processInfo.operatingSystemVersionString,
        sample: "sample.wav", speechLevel: 0, raisedLevel: 0, noiseLevel: 0, rows: []
    )
    private let microphones = Microphones()
    private let folder: URL
    private var film: URL?
    private var tries = 0
    private var autoRunning = false
    private(set) var busy = false

    init() {
        let name = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)
        ))
        folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".openramble/three-mics/takes/\(name)")
    }

    /// How far the raised voice will stand over the noise, in dB. People raise it by about eight;
    /// after the practice sentence it is known.
    var distance: Double? { noise.map { (tries > 0 ? session.raisedLevel : session.speechLevel + 8) - $0 } }

    /// The page ends without the space bar.
    var goesOnByItself: Bool { if case .reading(let index) = step { Item.all[index].seconds != nil } else { false } }

    /// The space bar.
    func next() {
        if let event = NSApplication.shared.currentEvent, event.type == .keyDown, event.isARepeat { return }
        run {
            switch self.step {
            case .welcome:
                // Films and sounds of a whole reading take about 1.5 GB.
                let free = try URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                guard free.volumeAvailableCapacityForImportantUsage ?? .max > 3_000_000_000 else {
                    throw Problem(words: "This Mac has less than 3 GB of free space. Please make some room and open this app again.")
                }
                try await self.microphones.ready()
                try await self.camera.ready()
                try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                self.step = .camera
                try await self.microphones.thereAndBack()
                self.session.bypassed = self.microphones.canBypass
            case .camera:
                guard let again = Item.again else {
                    self.step = .sample
                    try await self.listen(.today, film: nil)
                    return
                }
                let before = self.folder.deletingLastPathComponent().appending(path: again.session)
                try FileManager.default.copyItem(at: before.appending(path: self.session.sample), to: self.folder.appending(path: self.session.sample))
                self.session.speechLevel = try JSONDecoder().decode(Session.self, from: Data(contentsOf: before.appending(path: "session.json"))).speechLevel
                try await self.hearNoise()
            case .sample:
                let (take, _) = try await self.taken()
                guard take.whole else { throw Problem(words: "The microphone changed while you were reading. Please open this app again.") }
                guard Double(take.channels.first?.count ?? 0) / take.rate > 8 || Microphones.pretend else {
                    throw Problem(words: "That was too short. Please open this app again and read the whole text.")
                }
                try write(take.channels, rate: take.rate, to: self.folder.appending(path: self.session.sample))
                self.session.speechLevel = loudness(take.channels[0], rate: take.rate, speechOnly: true)
                try await self.read(0)
            case .reading(let index):
                try await self.finished(index)
            case .noise:
                guard self.noise != nil else { return }
                self.step = .practice
                try await self.listen(.today, film: nil)
            case .practice:
                let (take, _) = try await self.taken()
                guard take.whole, let noise = self.noise else {
                    self.microphones.stop()
                    try await self.hearNoise()
                    return
                }
                self.session.raisedLevel = loudness(take.channels[0], rate: take.rate, speechOnly: true)
                self.session.noiseLevel = noise
                self.tries += 1
                self.tooQuiet = self.session.raisedLevel - noise > 8
                if self.tooQuiet, self.tries < 4, !Microphones.pretend {
                    try await self.hearNoise()
                } else {
                    try await self.hush()
                    try await self.read(Item.firstLoud ?? 0)
                }
            case .hush:
                break
            case .done, .problem:
                NSApplication.shared.terminate(nil)
            }
        }
    }

    /// The R key: the same sentence once more.
    func again() {
        guard case .reading(let index) = step, listening, !busy else { return }
        run { try await self.read(index) }
    }

    /// Presses the buttons automatically when THREE_PRETEND=1 and THREE_PRETEND_GO=1.
    func go() {
        guard Microphones.pretendGo, !autoRunning else { return }
        autoRunning = true
        Task {
            while true {
                switch step {
                case .welcome, .camera:
                    if !busy { next() }
                case .sample, .practice:
                    if !busy, listening { next() }
                case .reading:
                    if !busy, listening, !goesOnByItself { next() }
                case .noise:
                    if !busy, noise != nil { next() }
                case .hush:
                    break
                case .done:
                    let kinds = Dictionary(grouping: session.rows, by: { $0.kind.rawValue }).mapValues(\.count)
                        .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                    let out = "Thank you\nfolder: \(folder.path(percentEncoded: false))\nrows: \(session.rows.count) (\(kinds))\n"
                    try? FileHandle.standardOutput.write(contentsOf: Data(out.utf8))
                    try? await Task.sleep(for: .milliseconds(100))
                    exit(0)
                case .problem(let text):
                    try? FileHandle.standardError.write(contentsOf: Data("error: \(text)\n".utf8))
                    exit(1)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            do { try await work() } catch {
                microphones.stop()
                camera.stop()
                listening = false
                step = .problem((error as? Problem)?.words ?? error.localizedDescription)
            }
            busy = false
        }
    }

    private func read(_ index: Int) async throws {
        listening = false
        step = .reading(index)
        let item = Item.all[index]
        try await listen(item.way, bypass: item.bypass, film: "\(item.sentence.id)-\(item.kind.rawValue)-\(item.way.rawValue).mov")
        guard let seconds = item.seconds else { return }
        try await Task.sleep(for: .seconds(Microphones.pretend ? 1 : seconds))
        try await finished(index)
    }

    /// Keeps what was read and goes on.
    private func finished(_ index: Int) async throws {
        let item = Item.all[index]
        let (take, pictures) = try await taken()
        guard take.whole else {
            microphones.stop()
            try await read(index)
            return
        }
        // A take counts only with the noise on. Asked for at most twice, in case the noise stays lower than it was.
        let first = loudness(Array(take.channels[0].prefix(Int(0.8 * take.rate))), rate: take.rate, speechOnly: false)
        if item.kind == .aloud, let room = rooms[item.way], first < room - 9, asked < 2 {
            asked += 1
            try await read(index)
            return
        }
        asked = 0
        try keep(take, pictures, item, name: "\(item.sentence.id)-\(item.kind.rawValue)-\(item.way.rawValue)")
        switch index + 1 {
        case let next where next == Item.firstLoud: try await hearNoise()
        case Item.all.count:
            microphones.stop()
            camera.stop()
            step = .done
        default: try await read(index + 1)
        }
    }

    private func listen(_ way: Way, bypass: Bool = true, film name: String?) async throws {
        listening = false
        try await microphones.turn(to: way, bypass: bypass)
        film = name.map { folder.appending(path: $0) }
        if let film { try await camera.begin(film) }
        microphones.begin()
        // The room and the closed mouth, before the first word.
        try await Task.sleep(for: .milliseconds(900))
        listening = true
    }

    private func taken() async throws -> (Take, [Double]?) {
        guard listening else { throw Problem(words: "The microphone was not ready.") }
        try await Task.sleep(for: .milliseconds(800))
        listening = false
        let take = microphones.finish()
        guard film != nil else { return (take, nil) }
        return (take, try await camera.finish())
    }

    /// Twelve seconds of the room each way, the person in the picture and silent.
    private func hush() async throws {
        step = .hush
        for way in [Way.today, .three] {
            let name = "room-\(way.rawValue)"
            var (take, pictures) = try await silence(way, name)
            if !take.whole {
                microphones.stop()
                (take, pictures) = try await silence(way, name)
            }
            guard take.whole else { throw Problem(words: "The microphone changed while it heard the room. Please open this app again.") }
            rooms[way] = loudness(take.channels[0], rate: take.rate, speechOnly: false)
            let nothing = Sentence(id: "room1", language: "", text: "")
            try keep(take, pictures, Item(sentence: nothing, kind: .silent, way: way), name: name)
        }
    }

    private func silence(_ way: Way, _ name: String) async throws -> (Take, [Double]?) {
        try await listen(way, film: "\(name).mov")
        try await Task.sleep(for: .seconds(Microphones.pretend ? 1 : 11))
        return try await taken()
    }

    private func keep(_ take: Take, _ pictures: [Double]?, _ item: Item, name: String) throws {
        try write(take.channels, rate: take.rate, to: folder.appending(path: "\(name).wav"))
        var row = Row(id: item.sentence.id, kind: item.kind, language: item.sentence.language, text: item.sentence.text,
                      way: item.way, round: item.round, file: "\(name).wav", start: take.start, bypassed: take.bypassed)
        if !take.apple.isEmpty {
            try write([take.apple], rate: take.appleRate, to: folder.appending(path: "\(name)-apple.wav"))
            (row.apple, row.appleStart) = ("\(name)-apple.wav", take.appleStart)
        }
        if let pictures { (row.film, row.pictures) = ("\(name).mov", pictures) }
        session.rows.append(row)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(session).write(to: folder.appending(path: "session.json"), options: .atomic)
    }

    private func hearNoise() async throws {
        try await microphones.turn(to: .today)
        noise = nil
        step = .noise
        microphones.begin()
        Task {
            while step == .noise {
                try? await Task.sleep(for: .milliseconds(1_000))
                guard step == .noise else { return }
                let take = microphones.finish()
                microphones.begin()
                let now = loudness(take.channels.first ?? [], rate: take.rate, speechOnly: false)
                noise = noise.map { 0.5 * $0 + 0.5 * now } ?? now
            }
        }
    }
}

// MARK: - What is seen

struct WalkView: View {
    let walk: Walk

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            page
                .frame(maxWidth: 720, alignment: .leading)
            Spacer(minLength: 0)
            footer
        }
        .padding(48)
        .frame(minWidth: 860, minHeight: 540)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { walk.go() }
    }

    @ViewBuilder private var page: some View {
        switch walk.step {
        case .welcome:
            words(Item.whispering ? "Your lips" : "Three microphones and your lips", """
                \(Item.whispering
                    ? "You whisper 10 short sentences, each twice, and then only move your lips for 6 more. It has to be quiet, no music. It takes about 4 minutes."
                    : Item.again == nil
                    ? "You read short sentences, first in quiet and then in loud noise, there each one twice. It takes about 7 minutes."
                    : "A few sentences once more, each one twice, this time all in loud noise. It takes about 4 minutes.")

                The Mac also films your face, to see if your lips can help Ramble hear. \
                Sound and films stay on this Mac.

                Sit where you usually sit, with light on your face, no headphones and no call running.
                """)
        case .camera:
            HStack(spacing: 36) {
                Group {
                    if Microphones.pretend { Color.gray } else { Mirror(session: walk.camera.session) }
                }
                .frame(width: 320, height: 180)
                .clipShape(.rect(cornerRadius: 16))
                words("Is your mouth in the picture?", "Then go on. The picture goes away now, and you just look at the sentences.")
            }
        case .sample:
            reading(voiceSample, "Read it in your normal voice", .secondary)
        case .noise:
            VStack(alignment: .leading, spacing: 28) {
                words(walk.tooQuiet ? "Still too quiet" : "Now the noise", """
                    Turn on people talking or songs, really loud, one or two metres away. \
                    Two devices on two sides are best, for example your iPhone and a TV. \
                    Choose something that plays without a break for 10 minutes.
                    """)
                meter
            }
        case .practice:
            reading("Even in all this noise you should understand every word I say.", "Read it aloud, over the noise", .secondary)
        case .hush:
            words("Say nothing now", "Look at the screen with your mouth closed until the next page comes. It takes half a minute. Leave the noise on.")
        case .reading(let index):
            let item = Item.all[index]
            VStack(alignment: .leading, spacing: 36) {
                ProgressView(value: Double(index), total: Double(Item.all.count))
                    .accessibilityLabel("Sentence \(index + 1) of \(Item.all.count)")
                switch item.kind {
                case .whispered where item.round == 2: reading(item.sentence.text, "Whisper it once more, the same way", .orange)
                case .whispered: reading(item.sentence.text, "Whisper it", .blue)
                case .lips: reading(item.sentence.text, "Only move your lips, without any voice", .purple)
                case .covered: reading(item.sentence.text, "Hold a hand in front of your mouth and read it aloud", .purple)
                case .away: reading(item.page ?? item.sentence.text, "No sentence this time", .purple)
                case .aloud where walk.asked > 0: reading(item.sentence.text, "The noise has stopped. Turn it on again, loud. Then press R and read this", .red)
                case .aloud where item.round == 2: reading(item.sentence.text, "Once more, the same way", .orange)
                case .silent: reading(item.page ?? "", "No sentence this time", .purple)
                case .aloud: reading(item.sentence.text, "Read it aloud", .secondary)
                }
            }
        case .done:
            words("Thank you", "That was all. \(Item.whispering ? "" : "You can turn off the noise. ")Claude sees that you have finished and starts to count.")
        case .problem(let text):
            words("That did not work", text)
        }
    }

    private var footer: some View {
        HStack(spacing: 20) {
            Button(action: walk.next) { Text(buttonName).frame(minWidth: 120) }
                .keyboardShortcut(.space, modifiers: [])
                .controlSize(.extraLarge)
                .buttonStyle(.borderedProminent)
                .disabled(walk.step == .hush || walk.goesOnByItself || walk.step == .camera && walk.busy)
            if case .reading = walk.step {
                Button("Read it again", action: walk.again)
                    .keyboardShortcut("r", modifiers: [])
                    .controlSize(.extraLarge)
            }
            Spacer()
            Text(hint).foregroundStyle(.secondary)
        }
    }

    private var buttonName: String {
        switch walk.step {
        case .welcome: "Start"
        case .sample, .practice, .reading: "I have read it"
        case .camera, .noise, .hush: "Go on"
        case .done, .problem: "Close"
        }
    }

    private var hint: String {
        switch walk.step {
        case .sample, .practice: "Press the space bar when you have read it"
        case .reading where walk.goesOnByItself: "Only 15 seconds"
        case .reading(let index) where Item.all[index].kind == .away: "Look back and press the space bar when you have finished"
        case .reading: "Space bar: next.  Need a break? Then press R before you go on"
        default: ""
        }
    }

    private var meter: some View {
        let distance = walk.distance
        let (text, colour): (String, Color) = switch distance {
        case nil: ("Listening to the room…", .secondary)
        case let value? where value > 7: ("Too quiet. Please make it louder.", .orange)
        case let value? where value < 0: ("Too loud. Please turn it down a little.", .orange)
        default: ("Good. Leave it like this.", .green)
        }
        return VStack(alignment: .leading, spacing: 12) {
            // Full: the room is as loud as the voice.
            Gauge(value: min(max(1 - (distance ?? 24) / 24, 0), 1)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(colour)
                .accessibilityLabel("Noise")
            Text(text).font(.title2).foregroundStyle(distance == nil ? .secondary : .primary)
        }
    }

    private func words(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 40, weight: .semibold))
            Text(text).font(.title2).lineSpacing(5).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func reading(_ text: String, _ how: String, _ colour: Color) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(how).font(.title2.weight(.semibold)).foregroundStyle(colour)
            Text(text)
                .font(.system(size: 32, weight: .medium))
                .lineSpacing(8)
                .opacity(walk.listening ? 1 : 0.25)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct WalkPage: View {
    @State private var walk = Walk()

    var body: some View { WalkView(walk: walk) }
}

#if !HEADLESS_TEST
@main
#endif
struct ThreeMicrophonesApp: App {
    var body: some Scene {
        Window("Three Microphones", id: "walk") {
            // With a plan in the app nobody reads: two phones play and the Mac listens (Played.swift).
            if let plan = Plan.bundled { ListeningPage(plan: plan) } else { WalkPage() }
        }
        .windowResizability(.contentMinSize)
    }
}
