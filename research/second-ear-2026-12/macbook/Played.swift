// The test in which nobody reads: one phone in front of the Mac speaks, another across the room plays noise, and the Mac
// listens to every sentence twice, once each way. Both times it is the very same sound (see played/make.py).
// It only records. played/session.py and count.py count.
//
//   ./build.sh OUT played/plan.json     builds "Three Microphones Alone.app"
//   THREE_PRETEND=1 THREE_PRETEND_SOUND=mix.wav THREE_PRETEND_BLOCKS=1 …
//                                       hears a file instead of the microphone, and stops after one person
import Accelerate
import AVFoundation
import SwiftUI

/// The times of plan.json, in seconds. Everything of one person is counted from the beginning of their block.
struct Plan: Decodable, Sendable {
    let block, mark, sample, sampleMost, firstSlot, slot: Double
    let slots: Int
    let blocks: [Person]

    struct Person: Decodable, Sendable { let who: String }

    static let bundled: Plan? = Bundle.main.url(forResource: "plan", withExtension: "json")
        .flatMap { try? JSONDecoder().decode(Plan.self, from: Data(contentsOf: $0)) }

    var minutes: Int { Int((Double(blocks.count) * block / 60).rounded(.up)) + 1 }
}

/// The short rising tone before each person.
enum Mark {
    static let rate = 16_000.0
    /// How alike the sound must be to the tone; 1 is the same. In pretend rooms with echo the tone has at least 0.41,
    /// the voices and the noise at most 0.14 (played/echo.py).
    static let threshold = 0.25
    static let sound: [Float] = (0 ..< 8_000).map { index in
        let time = Double(index) / rate, long = 0.5, low = 700.0, high = 4_500.0
        let phase = 2 * .pi * low * long / log(high / low) * (pow(high / low, time / long) - 1)
        return Float(cos(phase) * pow(0.5 - 0.5 * cos(2 * .pi * Double(index) / 7_999), 0.25))
    }

    /// Best match to the tone in `heard`: start in seconds from the first sample, and how alike it is (0 to 1).
    static func best(in heard: [Float], rate from: Double) -> (at: Double, alike: Double)? {
        guard from > 0, from.truncatingRemainder(dividingBy: rate) == 0 else { return nil }
        let step = Int(from / rate)
        guard step > 0, heard.count / step > 2 * sound.count else { return nil }
        let small = (0 ..< heard.count / step).map { index in
            heard[(index * step) ..< ((index + 1) * step)].reduce(0, +) / Float(step)
        }
        var energy = [0.0]
        energy.reserveCapacity(small.count + 1)
        for sample in small { energy.append(energy[energy.count - 1] + Double(sample * sample)) }
        let own = Double(vDSP.sumOfSquares(sound)).squareRoot()
        var best = (place: 0, alike: 0.0)
        for (place, value) in vDSP.correlate(small, withKernel: sound).enumerated() where place + sound.count < energy.count {
            let alike = Double(abs(value)) / (own * (max(energy[place + sound.count] - energy[place], 0) + 1e-9).squareRoot())
            if alike > best.alike { best = (place, alike) }
        }
        return (Double(best.place) / rate, best.alike)
    }

    /// Where the tone begins, in seconds from the first sample, if it is there.
    static func find(in heard: [Float], rate from: Double) -> Double? {
        guard let match = best(in: heard, rate: from), match.alike > threshold else { return nil }
        return match.at
    }
}

/// One piece of sound as it was recorded. played/session.py finds out what was said in it.
struct Piece: Codable {
    var block: Int
    /// Nothing for the voice sample.
    var slot: Int?
    var way: Way
    var file: String
    /// Seconds of the Mac's own clock: the beginning of the person's block, and the first sample.
    var blockStart: Double
    var start: Double?
    var bypassed: Bool?
}

struct PlayedSession: Codable {
    var version = 3
    var pretend = Microphones.pretend
    var system = ProcessInfo.processInfo.operatingSystemVersionString
    var pieces: [Piece] = []
}

@MainActor
@Observable
final class Listening {
    enum Step: Equatable {
        case welcome
        case loudness
        case person(Int)
        case done
        case problem(String)
    }

    private(set) var step = Step.welcome
    /// How far the voices stand over the noise, in dB.
    private(set) var distance: Double?
    private(set) var noiseIsMissing = false
    private(set) var finished = 0

    private let plan: Plan
    private let microphones = Microphones()
    private let folder: URL
    private var session = PlayedSession()
    private var work: Task<Void, Never>?
    private var awake: (any NSObjectProtocol)?
    private var foundMarks: [(blockStart: Double, alike: Double)] = []
    private var autoRunning = false

    init(plan: Plan) {
        self.plan = plan
        let name = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)-played",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)
        ))
        folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".openramble/three-mics/takes/\(name)")
    }

    var total: Int { ProcessInfo.processInfo.environment["THREE_PRETEND_BLOCKS"].flatMap(Int.init) ?? plan.blocks.count }

    func start() {
        guard work == nil else { return }
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Listening to the test")
        work = Task {
            do {
                try await microphones.ready()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try await microphones.thereAndBack()
                step = .loudness
                try await listen()
            } catch is CancellationError {} catch {
                step = .problem((error as? Problem)?.words ?? error.localizedDescription)
            }
            if case .problem = step {} else { step = .done }
            microphones.stop()
            if let awake {
                ProcessInfo.processInfo.endActivity(awake)
                self.awake = nil
            }
        }
    }

    /// What is finished counts, also when it is stopped early.
    func stop() { work?.cancel() }

    /// Presses Start automatically when THREE_PRETEND=1 and THREE_PRETEND_GO=1.
    func go() {
        guard Microphones.pretendGo, !autoRunning else { return }
        autoRunning = true
        Task {
            while true {
                switch step {
                case .welcome:
                    if work == nil { start() }
                case .loudness, .person:
                    break
                case .done:
                    var lines = [
                        "Thank you",
                        "folder: \(folder.path(percentEncoded: false))",
                        "finished: \(finished) of \(plan.blocks.count)",
                    ]
                    for (index, mark) in foundMarks.enumerated() {
                        lines.append(String(format: "mark %d: alike=%.3f threshold=%.2f", index + 1, mark.alike, Mark.threshold))
                    }
                    try? FileHandle.standardOutput.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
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

    private var now: Double { CMClockGetHostTimeClock().time.seconds }

    private func wait(until time: Double) async throws {
        let left = time - now
        if left > 0 { try await Task.sleep(for: .seconds(left)) } else { try Task.checkCancellation() }
    }

    private func listen() async throws {
        var first: Double?
        while finished < total {
            guard let begin = try await nextPerson() else { return }
            let origin = first ?? begin
            first = origin
            let block = Int(((begin - origin) / plan.block).rounded())
            guard block < plan.blocks.count else { return }
            step = .person(block)
            try await hear(block, from: begin)
            finished += 1
            if block == plan.blocks.count - 1 { return }
        }
    }

    /// Listens as today until the tone comes, and says when the person's block began. Nothing if the sounds are over.
    private func nextPerson() async throws -> Double? {
        let began = now
        var levels: [Double] = [], playing = false
        try await microphones.turn(to: .today)
        microphones.begin()
        var kept: [Float] = [], keptFrom = 0.0
        while now - began < 2 * plan.block {
            try await Task.sleep(for: .seconds(1))
            let take = microphones.finish()
            microphones.begin()
            guard take.whole, let start = take.start, let sound = take.channels.first else { continue }
            guard take.rate.truncatingRemainder(dividingBy: Mark.rate) == 0 else {
                throw Problem(words: "The microphone speaks a format this test does not know.")
            }
            // Two seconds are looked at together, so that the tone is never cut in half.
            if !kept.isEmpty, let match = Mark.best(in: kept + sound, rate: take.rate), match.alike > Mark.threshold {
                let before = Double(kept.count) / take.rate
                let place = match.at
                let blockStart = (place < before ? keptFrom + place : start + place - before) - plan.mark
                foundMarks.append((blockStart: blockStart, alike: match.alike))
                return blockStart
            }
            (kept, keptFrom) = (sound, start)
            if step == .loudness {
                let level = loudness(sound, rate: take.rate, speechOnly: false)
                // The silence before the phones play says nothing about the voices and the noise.
                if !playing, let quiet = levels.min(), level > quiet + 10 { (playing, levels) = (true, []) }
                levels = Array((levels + [level]).suffix(20))
                distance = Self.distance(levels)
            }
        }
        if finished > 0 { return nil }
        throw Problem(words: "I didn't hear the voices for a while. Please open this app again and start both phones from the beginning.")
    }

    /// In half of the twenty seconds a voice speaks, in the other half there is only noise.
    nonisolated static func distance(_ levels: [Double]) -> Double? {
        guard levels.count == 20 else { return nil }
        let sorted = levels.sorted()
        let noise = pow(10, sorted[4] / 10), both = pow(10, sorted[14] / 10)
        return 10 * log10(max(both - noise, noise / 1_000) / noise)
    }

    private func hear(_ block: Int, from begin: Double) async throws {
        var pieces: [Piece] = []
        func keep(_ slot: Int?, _ way: Way) throws -> Double {
            let take = microphones.finish()
            guard take.whole, let sound = take.channels.first else { return -140 }
            let name = String(format: "%02d", block + 1) + (slot.map { "-\($0)-\(way.rawValue).wav" } ?? "-sample.wav")
            try write(take.channels, rate: take.rate, to: folder.appending(path: name))
            pieces.append(Piece(block: block, slot: slot, way: way, file: name, blockStart: begin, start: take.start, bypassed: take.bypassed))
            return loudness(Array(sound.prefix(Int(0.8 * take.rate))), rate: take.rate, speechOnly: false)
        }
        microphones.begin()
        try await wait(until: begin + plan.sample + plan.sampleMost + 0.5)
        let quiet = try keep(nil, .today)
        for slot in 0 ..< plan.slots {
            let from = begin + plan.firstSlot + Double(slot) * plan.slot
            try await wait(until: from - 0.2)
            // Which way hears a sentence first changes from sentence to sentence and from person to person.
            let way: Way = (block + slot / 2 + slot) % 2 == 0 ? .today : .three
            try await microphones.turn(to: way)
            microphones.begin()
            try await wait(until: from + plan.slot - 0.2)
            let room = try keep(slot, way)
            noiseIsMissing = way == .today && room < quiet + 6 || way == .three && noiseIsMissing
        }
        session.pieces += pieces
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(session).write(to: folder.appending(path: "pieces.json"), options: .atomic)
    }
}

struct ListeningPage: View {
    @State private var listening: Listening
    private let plan: Plan

    init(plan: Plan) {
        self.plan = plan
        _listening = State(initialValue: Listening(plan: plan))
    }

    var body: some View { ListeningView(listening: listening, plan: plan) }
}

struct ListeningView: View {
    let listening: Listening
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Spacer(minLength: 0)
            page
            Spacer(minLength: 0)
            button
        }
        .frame(maxWidth: 720, alignment: .leading)
        .padding(48)
        .frame(minWidth: 860, minHeight: 540)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { listening.go() }
    }

    @ViewBuilder private var page: some View {
        switch listening.step {
        case .welcome:
            words("The Mac listens alone", """
                Nobody has to read. It takes \(plan.minutes) minutes.

                1. Put your iPhone where your head usually is, about 50 cm from the Mac, its lower edge towards the Mac. It plays "voices".
                2. Put a second phone, tablet or speaker 2 metres away, turned to a wall. It plays "noise". Two of them on two sides are even better.
                3. Switch on Do Not Disturb on both phones, and leave the Mac open: a call or a closed lid spoils the test.
                4. Press Start here, then start all sounds, at most 3 seconds apart.

                The recordings stay on this Mac.
                """)
        case .loudness:
            words("Set the loudness", "Both at about the loudness of people talking. You have one minute, then it goes on by itself.")
            meter
        case .person(let index):
            words("Listening", "You can leave the room. Please keep it quiet and don't use this Mac.")
            ProgressView(value: Double(index), total: Double(plan.blocks.count))
                .accessibilityLabel("Person \(index + 1) of \(plan.blocks.count)")
            if listening.noiseIsMissing {
                Text("I don't hear the noise. Is the second phone still playing?").font(.title2).foregroundStyle(.red)
            }
        case .done:
            words("Thank you", "\(listening.finished) of \(plan.blocks.count) voices are saved on this Mac. You can stop both sounds.")
        case .problem(let text):
            words("That did not work", text)
        }
    }

    @ViewBuilder private var button: some View {
        switch listening.step {
        case .welcome: big("Start", listening.start)
        case .loudness, .person: big("Stop", listening.stop)
        case .done, .problem: big("Close") { NSApplication.shared.terminate(nil) }
        }
    }

    private func big(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(name).frame(minWidth: 120) }
            .controlSize(.extraLarge)
            .buttonStyle(.borderedProminent)
    }

    private var meter: some View {
        let distance = listening.distance
        let (text, colour): (String, Color) = switch distance {
        case nil: ("Listening…", .secondary)
        case let value? where value > 8: ("Make the noise louder, or the voices quieter.", .orange)
        case let value? where value < 3: ("Make the noise quieter, or the voices louder.", .orange)
        default: ("Good. Leave it like this.", .green)
        }
        return VStack(alignment: .leading, spacing: 12) {
            Gauge(value: min(max(((distance ?? -9) + 9) / 24, 0), 1)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(colour)
                .accessibilityLabel("Voices over noise")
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
}
