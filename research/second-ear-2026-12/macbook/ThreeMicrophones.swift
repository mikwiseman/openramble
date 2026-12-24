// A small test app: the same sentences with today's sound and with the
// MacBook's three microphones, in noise. It only records. count.py counts.
//
//   ./build.sh            builds "Three Microphones.app"
//   THREE_PRETEND=1 …     walks through it without opening a microphone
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
].enumerated().map { Sentence(id: String(format: "%02d", $0.offset + 1), language: $0.element.0, text: $0.element.1) }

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

    /// Also forgets how many channels there were: the next sound says it anew.
    func clear() { lock.withLock { sounds = []; changed = false } }
    var all: [[Float]] { lock.withLock { sounds } }
    /// The number of channels changed on the way, and sound was left out.
    var broken: Bool { lock.withLock { changed } }

    /// Every channel of every stream of the device.
    func add(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        lock.withLock {
            let count = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
            if sounds.isEmpty { sounds = Array(repeating: [], count: count) }
            guard sounds.count == count else { changed = true; return }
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
    func add(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let step = buffer.stride
        lock.withLock {
            if sounds.isEmpty { sounds = [[]] }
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
}

@MainActor
final class Microphones {
    static let pretend = ProcessInfo.processInfo.environment["THREE_PRETEND"] != nil

    private var device = AudioDeviceID(0)
    private var proc: AudioDeviceIOProcID?
    private var engine: AVAudioEngine?
    private var rate = 48_000.0
    private var appleRate = 48_000.0
    private var began = Date()
    private let heard = Heard()
    private let apple = Heard()
    private(set) var way: Way?

    func ready() async throws {
        if Self.pretend { return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Problem(words: "Please allow the microphone in System Settings, Privacy & Security, Microphone. Then open this app again.")
        }
        guard let found = builtInMicrophone() else { throw Problem(words: "This Mac has no built-in microphone.") }
        guard defaultInput() == found else {
            throw Problem(words: "Please choose the MacBook's own microphone in System Settings, Sound, Input. Then open this app again.")
        }
        device = found
    }

    func turn(to next: Way) async throws {
        guard way != next else { return }
        stop()
        if !Self.pretend {
            if next == .three { try startVoiceProcessing() }
            try await waitForChannels(next)
            try listen()
        }
        way = next
        try await Task.sleep(for: .milliseconds(300))
    }

    func begin() {
        began = Date()
        heard.clear()
        apple.clear()
    }

    func finish() -> Take {
        if Self.pretend { return pretended() }
        let channels = heard.all
        return Take(channels: channels, rate: rate, apple: way == .three ? apple.all.first ?? [] : [], appleRate: appleRate,
                    whole: !heard.broken && !channels.isEmpty && (channels.count > 1) == (way == .three))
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
        engine.inputNode.installTap(onBus: 0, bufferSize: 4_800, format: nil) { @Sendable buffer, _ in apple.add(buffer) }
        engine.prepare()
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
        guard AudioDeviceCreateIOProcIDWithBlock(&made, device, nil, { @Sendable _, input, _, _, _ in heard.add(input) }) == noErr,
              let made, AudioDeviceStart(device, made) == noErr else {
            throw Problem(words: "Could not listen to the microphone.")
        }
        proc = made
    }

    private func pretended() -> Take {
        let frames = Int(Date().timeIntervalSince(began) * rate)
        let noise = { (0 ..< frames).map { _ in Float.random(in: -0.01 ... 0.01) } }
        return Take(channels: (0 ..< (way == .three ? 3 : 1)).map { _ in noise() }, rate: rate, apple: way == .three ? noise() : [], appleRate: rate, whole: true)
    }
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
    var language: String
    var text: String
    var way: Way
    var round: Int
    var file: String
    var apple: String?
}

struct Session: Codable {
    var pretend: Bool
    var system: String
    var sample: String
    var speechLevel: Double
    var noiseLevel: Double
    var rows: [Row]
}

// MARK: - The walk through

@MainActor
@Observable
final class Walk {
    enum Step: Equatable {
        case welcome
        case sample
        case noise
        case hush
        case reading(Int)
        case done
        case problem(String)
    }

    /// Each sentence twice, once each way. Whoever comes first changes from sentence to sentence.
    static let plan: [(sentence: Sentence, way: Way, round: Int)] = (1 ... 2).flatMap { round in
        sentences.enumerated().map { index, sentence in
            (sentence, (index / 2 + round) % 2 == 0 ? Way.today : .three, round)
        }
    }

    private(set) var step = Step.welcome
    /// The microphones listen and the words can be read.
    private(set) var listening = false
    private(set) var noise: Double?
    private var session = Session(
        pretend: Microphones.pretend, system: ProcessInfo.processInfo.operatingSystemVersionString,
        sample: "sample.wav", speechLevel: 0, noiseLevel: 0, rows: []
    )
    private let microphones = Microphones()
    private let folder: URL
    private var busy = false

    init() {
        let name = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)
        ))
        folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".openramble/three-mics/takes/\(name)")
    }

    /// How much louder the voice is than the room, in dB.
    var distance: Double? { noise.map { session.speechLevel - $0 } }

    /// The space bar.
    func next() {
        if let event = NSApplication.shared.currentEvent, event.type == .keyDown, event.isARepeat { return }
        run {
            switch self.step {
            case .welcome:
                try await self.microphones.ready()
                try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
                self.step = .sample
                // There and back once, so that a Mac that can't do it says so before anything is read.
                try await self.microphones.turn(to: .three)
                try await self.listen(.today)
            case .sample:
                let take = try await self.taken()
                guard take.whole else { throw Problem(words: "The microphone changed while you were reading. Please open this app again.") }
                guard Double(take.channels.first?.count ?? 0) / take.rate > 8 || Microphones.pretend else {
                    throw Problem(words: "That was too short. Please open this app again and read the whole text.")
                }
                try write(take.channels, rate: take.rate, to: self.folder.appending(path: self.session.sample))
                self.session.speechLevel = loudness(take.channels[0], rate: take.rate, speechOnly: true)
                self.step = .noise
                self.microphones.begin()
                self.watchNoise()
            case .noise:
                guard let noise = self.noise else { return }
                self.session.noiseLevel = noise
                self.step = .hush
                for way in [Way.today, .three] {
                    try await self.microphones.turn(to: way)
                    self.microphones.begin()
                    try await Task.sleep(for: .seconds(5))
                    let room = self.microphones.finish()
                    guard room.whole else { throw Problem(words: "The microphone changed while it heard the room. Please open this app again.") }
                    try write(room.channels, rate: room.rate, to: self.folder.appending(path: "room-\(way.rawValue).wav"))
                }
                try await self.read(0)
            case .reading(let index):
                let take = try await self.taken()
                guard take.whole else {
                    self.microphones.stop()
                    try await self.read(index)
                    return
                }
                try self.keep(take, Self.plan[index])
                if index + 1 < Self.plan.count {
                    try await self.read(index + 1)
                } else {
                    self.microphones.stop()
                    self.step = .done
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
        guard case .reading = step, listening, !busy else { return }
        microphones.begin()
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            do { try await work() } catch {
                microphones.stop()
                listening = false
                step = .problem((error as? Problem)?.words ?? error.localizedDescription)
            }
            busy = false
        }
    }

    private func read(_ index: Int) async throws {
        listening = false
        step = .reading(index)
        try await listen(Self.plan[index].way)
    }

    private func listen(_ way: Way) async throws {
        try await microphones.turn(to: way)
        microphones.begin()
        // The room alone, before the first word.
        try await Task.sleep(for: .milliseconds(400))
        listening = true
    }

    private func taken() async throws -> Take {
        guard listening else { throw Problem(words: "The microphone was not ready.") }
        try await Task.sleep(for: .milliseconds(250))
        listening = false
        return microphones.finish()
    }

    private func keep(_ take: Take, _ plan: (sentence: Sentence, way: Way, round: Int)) throws {
        let name = "\(plan.sentence.id)-\(plan.way.rawValue)"
        try write(take.channels, rate: take.rate, to: folder.appending(path: "\(name).wav"))
        var row = Row(id: plan.sentence.id, language: plan.sentence.language, text: plan.sentence.text,
                      way: plan.way, round: plan.round, file: "\(name).wav")
        if !take.apple.isEmpty {
            try write([take.apple], rate: take.appleRate, to: folder.appending(path: "\(name)-apple.wav"))
            row.apple = "\(name)-apple.wav"
        }
        session.rows.append(row)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(session).write(to: folder.appending(path: "session.json"), options: .atomic)
    }

    private func watchNoise() {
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
    }

    @ViewBuilder private var page: some View {
        switch walk.step {
        case .welcome:
            words("Three microphones", """
                You will read a short text in quiet, and then twenty sentences in noise, each of them twice. \
                It takes about six minutes.

                Sit where you usually sit, with no headphones and no call running. \
                The recordings stay on this Mac.
                """)
        case .sample:
            reading(voiceSample, note: "In quiet, in your normal voice")
        case .noise:
            VStack(alignment: .leading, spacing: 28) {
                words("Now the noise", """
                    Play the café sound on your iPhone, one or two metres away from you, not on this table. \
                    Real people talking are even better.
                    """)
                meter
            }
        case .hush:
            words("Please say nothing", "For twelve seconds your Mac hears only the room.")
        case .reading(let index):
            VStack(alignment: .leading, spacing: 36) {
                ProgressView(value: Double(index), total: Double(Walk.plan.count))
                    .accessibilityLabel("Sentence \(index + 1) of \(Walk.plan.count)")
                reading(Walk.plan[index].sentence.text, note: nil)
            }
        case .done:
            words("Thank you", "That was all. You can stop the noise now. Write “done” in the chat with Claude, and the counting starts.")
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
                .disabled(walk.step == .hush)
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
        case .sample, .reading: "I have read it"
        case .noise, .hush: "Go on"
        case .done, .problem: "Close"
        }
    }

    private var hint: String {
        switch walk.step {
        case .sample: "Press the space bar when you have read it"
        case .reading: "Space bar: next.  R: read it again"
        default: ""
        }
    }

    private var meter: some View {
        let distance = walk.distance
        let (text, colour): (String, Color) = switch distance {
        case nil: ("Listening to the room…", .secondary)
        case let value? where value > 8: ("Too quiet. Please make it louder.", .orange)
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

    private func reading(_ text: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(walk.listening ? note ?? "Read it now" : "One moment…").font(.title3).foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 32, weight: .medium))
                .lineSpacing(8)
                .opacity(walk.listening ? 1 : 0.25)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@main
struct ThreeMicrophonesApp: App {
    @State private var walk = Walk()

    var body: some Scene {
        Window("Three Microphones", id: "walk") { WalkView(walk: walk) }
            .windowResizability(.contentMinSize)
    }
}
