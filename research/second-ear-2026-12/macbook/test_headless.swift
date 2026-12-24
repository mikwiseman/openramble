// Headless command-line test for the windowless logic in ThreeMicrophones.swift and Played.swift:
// tone finder (Mark), loudness/distance sums, WAV writing, plan/item schedules, and JSON session writing.
//
// Compile without opening a window:
//   swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" -DHEADLESS_TEST -parse-as-library \
//     ThreeMicrophones.swift Played.swift test_headless.swift -o test_headless
//
// Run self-tests:
//   ./test_headless played/plan.json
// Run tone finder on WAV files (for comparison with played/echo.py):
//   ./test_headless --mark file1.wav [file2.wav ...]
import AVFoundation
import Foundation

private struct SplitMix64 {
    var state: UInt64

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform float in [-1, 1].
    mutating func nextUniform() -> Float {
        let unit = Double(nextUInt64() >> 11) / Double(1 << 53)
        return Float(2 * unit - 1)
    }
}

private struct MarkReport: Encodable {
    let file: String
    let rate: Double
    let samples: Int
    let at: Double?
    let alike: Double?
    let found: Bool
}

@main
struct HeadlessTest {
    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.first == "--mark" {
                try runMark(Array(args.dropFirst()))
            } else {
                let planPath = args.first ?? "played/plan.json"
                try runSelfTests(planPath: planPath)
            }
        } catch let problem as Problem {
            try? FileHandle.standardError.write(contentsOf: Data("FAIL: \(problem.words)\n".utf8))
            exit(1)
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func resolve(_ path: String) -> URL {
        path.hasPrefix("/")
            ? URL(filePath: path)
            : URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory).appending(path: path)
    }

    private static func readWav(_ path: String) throws -> (samples: [Float], rate: Double) {
        let file = try AVAudioFile(forReading: resolve(path))
        var samples: [Float] = []
        if file.length > 0 { samples.reserveCapacity(Int(file.length)) }
        guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            throw Problem(words: "Could not allocate buffer for \(path)")
        }
        while file.framePosition < file.length {
            chunk.frameLength = 0
            try file.read(into: chunk)
            let frames = Int(chunk.frameLength)
            if frames == 0 { break }
            guard let data = chunk.floatChannelData else {
                throw Problem(words: "No float channel data in \(path)")
            }
            samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: frames))
        }
        return (samples, file.processingFormat.sampleRate)
    }

    private static func runMark(_ paths: [String]) throws {
        var reports: [MarkReport] = []
        for path in paths {
            let (samples, rate) = try readWav(path)
            let match = Mark.best(in: samples, rate: rate)
            let found = Mark.find(in: samples, rate: rate) != nil
            reports.append(MarkReport(
                file: path,
                rate: rate,
                samples: samples.count,
                at: match?.at,
                alike: match?.alike,
                found: found
            ))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(reports)
        try? FileHandle.standardOutput.write(contentsOf: data)
        try? FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Problem(words: message) }
    }

    private static func runSelfTests(planPath: String) throws {
        try testMark()
        try testSums()
        let tmp = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
            .appending(path: ".headless-test-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: tmp)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try testWavWrite(in: tmp)
        try testPlanAndItems(planPath: planPath)
        try testSessionAndPiecesJSON(in: tmp)
        print("ALL HEADLESS TESTS PASSED")
    }

    private static func testMark() throws {
        // 1. Clean tone at 16 kHz.
        let sr16 = 16_000.0
        var buf16 = [Float](repeating: 0, count: 32_000)
        let offset16 = Int(0.65 * sr16)
        for i in 0 ..< Mark.sound.count { buf16[offset16 + i] = Mark.sound[i] * 0.35 }
        let m16 = Mark.best(in: buf16, rate: sr16)
        try check(m16 != nil, "Mark.best returned nil on clean 16 kHz tone")
        try check(abs(m16!.at - 0.65) < 0.001, "16 kHz tone at \(m16!.at), expected 0.65")
        try check(m16!.alike > 0.999, "16 kHz clean tone alike \(m16!.alike), expected > 0.999")
        try check(Mark.find(in: buf16, rate: sr16) != nil, "Mark.find missed clean 16 kHz tone")

        // 2. Clean tone at 48 kHz (generated directly at 48 kHz).
        let sr48 = 48_000.0
        let tone48: [Float] = (0 ..< 24_000).map { index in
            let time = Double(index) / sr48, long = 0.5, low = 700.0, high = 4_500.0
            let phase = 2 * .pi * low * long / log(high / low) * (pow(high / low, time / long) - 1)
            return Float(cos(phase) * pow(0.5 - 0.5 * cos(2 * .pi * Double(index) / 23_999), 0.25))
        }
        var buf48 = [Float](repeating: 0, count: 96_000)
        let offset48 = Int(0.70 * sr48)
        for i in 0 ..< tone48.count { buf48[offset48 + i] = tone48[i] * 0.35 }
        let m48 = Mark.best(in: buf48, rate: sr48)
        try check(m48 != nil, "Mark.best returned nil on clean 48 kHz tone")
        try check(abs(m48!.at - 0.70) < 0.002, "48 kHz tone at \(m48!.at), expected 0.70")
        try check(m48!.alike > 0.95, "48 kHz clean tone alike \(m48!.alike), expected > 0.95")

        // 3. Tone at 48 kHz plus white noise (~10 dB SNR).
        var rng = SplitMix64(state: 42)
        let noisy48 = buf48.map { $0 + rng.nextUniform() * 0.12 }
        let mNoisy = Mark.best(in: noisy48, rate: sr48)
        try check(mNoisy != nil, "Mark.best returned nil on noisy 48 kHz tone")
        try check(abs(mNoisy!.at - 0.70) < 0.002, "Noisy 48 kHz tone at \(mNoisy!.at), expected 0.70")
        try check(mNoisy!.alike > 0.45, "Noisy 48 kHz tone alike \(mNoisy!.alike), expected > 0.45")
        try check(Mark.find(in: noisy48, rate: sr48) != nil, "Mark.find missed noisy 48 kHz tone")

        // 4. Pure white noise and pure sine wave must be rejected.
        let pureNoise = (0 ..< 96_000).map { _ in rng.nextUniform() * 0.2 }
        let mNoise = Mark.best(in: pureNoise, rate: sr48)
        try check(mNoise != nil && mNoise!.alike < 0.15, "Pure noise alike \(mNoise?.alike ?? -1), expected < 0.15")
        try check(Mark.find(in: pureNoise, rate: sr48) == nil, "Mark.find false positive on white noise")

        let pureSine = (0 ..< 96_000).map { Float(0.2 * sin(2 * .pi * 1_000 * Double($0) / sr48)) }
        let mSine = Mark.best(in: pureSine, rate: sr48)
        try check(mSine != nil && mSine!.alike < 0.15, "Pure sine alike \(mSine?.alike ?? -1), expected < 0.15")
        try check(Mark.find(in: pureSine, rate: sr48) == nil, "Mark.find false positive on pure sine")

        // 5. Edge cases: short buffer and non-multiple rate.
        try check(Mark.best(in: [Float](repeating: 0, count: 12_000), rate: sr16) == nil, "Short buffer should return nil")
        try check(Mark.best(in: [Float](repeating: 0, count: 88_200), rate: 44_100) == nil, "44.1 kHz should return nil")

        print(String(format: "mark: 16k=%.4f@%.4fs 48k=%.4f@%.4fs noisy48k=%.4f@%.4fs noise=%.4f sine=%.4f",
                     m16!.alike, m16!.at, m48!.alike, m48!.at, mNoisy!.alike, mNoisy!.at, mNoise!.alike, mSine!.alike))
    }

    private static func testSums() throws {
        let sr = 48_000.0
        let amp = 0.1
        let sine = (0 ..< 48_000).map { Float(amp * sin(2 * .pi * 1_000 * Double($0) / sr)) }
        let expectedDb = 20 * log10(amp / 2.0.squareRoot())
        let fullDb = loudness(sine, rate: sr, speechOnly: false)
        let speechDb = loudness(sine, rate: sr, speechOnly: true)
        try check(abs(fullDb - expectedDb) < 0.05, "loudness(full) \(fullDb) != \(expectedDb)")
        try check(abs(speechDb - expectedDb) < 0.05, "loudness(speechOnly) \(speechDb) != \(expectedDb)")

        let halfSilent = [Float](repeating: 0, count: 48_000) + sine
        let halfFull = loudness(halfSilent, rate: sr, speechOnly: false)
        let halfSpeech = loudness(halfSilent, rate: sr, speechOnly: true)
        try check(abs(halfFull - (expectedDb - 3.0103)) < 0.2, "half-silent full \(halfFull) != \(expectedDb - 3.0103)")
        try check(abs(halfSpeech - expectedDb) < 0.2, "half-silent speechOnly \(halfSpeech) != \(expectedDb)")

        try check(loudness([Float](repeating: 0, count: 48_000), rate: sr, speechOnly: false) == -140, "silence loudness != -140")
        try check(loudness([], rate: sr, speechOnly: false) == -140, "empty loudness != -140")

        // Listening.distance
        try check(Listening.distance(Array(repeating: -30.0, count: 19)) == nil, "distance with 19 values must be nil")
        let mixLevels = Array(repeating: -30.0, count: 10) + Array(repeating: -24.0, count: 10)
        let dist = Listening.distance(mixLevels)
        let expectedDist = 10 * log10((pow(10.0, -2.4) - pow(10.0, -3.0)) / pow(10.0, -3.0))
        try check(dist != nil && abs(dist! - expectedDist) < 0.01, "distance \(dist ?? .nan) != \(expectedDist)")
        let flatDist = Listening.distance(Array(repeating: -30.0, count: 20))
        try check(flatDist != nil && abs(flatDist! - (-30.0)) < 0.01, "flat distance \(flatDist ?? .nan) != -30")

        print(String(format: "sums: sine=%.2fdB halfFull=%.2fdB halfSpeech=%.2fdB dist=%.2fdB flat=%.2fdB",
                     fullDb, halfFull, halfSpeech, dist!, flatDist!))
    }

    private static func testWavWrite(in dir: URL) throws {
        let sr = 48_000.0
        let c0: [Float] = (0 ..< 480).map { Float(0.25 * sin(2 * .pi * 440 * Double($0) / sr)) }
        let c1: [Float] = (0 ..< 480).map { Float(0.50 * cos(2 * .pi * 880 * Double($0) / sr)) }
        let c2: [Float] = (0 ..< 480).map { Float(-0.10 * sin(2 * .pi * 220 * Double($0) / sr)) }

        let monoURL = dir.appending(path: "mono.wav")
        try write([c0], rate: sr, to: monoURL)
        let monoRaw = try Data(contentsOf: monoURL)
        try check(monoRaw.count == 44 + 480 * 4, "mono WAV byte count \(monoRaw.count)")
        try check(String(decoding: monoRaw[0 ..< 4], as: UTF8.self) == "RIFF", "mono WAV missing RIFF")
        try check(String(decoding: monoRaw[8 ..< 16], as: UTF8.self) == "WAVEfmt ", "mono WAV missing WAVEfmt ")
        let monoAudio = try readWav(monoURL.path(percentEncoded: false))
        try check(monoAudio.rate == sr && monoAudio.samples.count == 480, "mono WAV readback mismatch")
        for i in 0 ..< 480 {
            try check(abs(monoAudio.samples[i] - c0[i]) < 1e-6, "mono sample mismatch at \(i)")
        }

        let threeURL = dir.appending(path: "three.wav")
        try write([c0, c1, c2], rate: sr, to: threeURL)
        let threeFile = try AVAudioFile(forReading: threeURL)
        try check(threeFile.processingFormat.channelCount == 3, "three WAV channels \(threeFile.processingFormat.channelCount)")
        try check(threeFile.processingFormat.sampleRate == sr, "three WAV rate \(threeFile.processingFormat.sampleRate)")
        try check(threeFile.length == 480, "three WAV length \(threeFile.length)")
        guard let buf = AVAudioPCMBuffer(pcmFormat: threeFile.processingFormat, frameCapacity: 480) else {
            throw Problem(words: "Could not allocate 3ch buffer")
        }
        try threeFile.read(into: buf)
        guard let data = buf.floatChannelData else { throw Problem(words: "No float channel data in 3ch WAV") }
        for i in 0 ..< 480 {
            try check(abs(data[0][i] - c0[i]) < 1e-6 && abs(data[1][i] - c1[i]) < 1e-6 && abs(data[2][i] - c2[i]) < 1e-6,
                      "3ch sample mismatch at \(i)")
        }

        var emptyThrew = false
        do { try write([[]], rate: sr, to: dir.appending(path: "empty.wav")) } catch is Problem { emptyThrew = true }
        try check(emptyThrew, "write([]) must throw Problem")
        print("wav: mono=480x1 three=480x3 round-trip OK")
    }

    private static func testPlanAndItems(planPath: String) throws {
        let data = try Data(contentsOf: resolve(planPath))
        let plan = try JSONDecoder().decode(Plan.self, from: data)
        try check(plan.blocks.count == 12, "plan blocks \(plan.blocks.count) != 12")
        try check(plan.slots == 8, "plan slots \(plan.slots) != 8")
        try check(plan.block == 115 && plan.mark == 1 && plan.sample == 4 && plan.sampleMost == 15, "plan block/mark/sample mismatch")
        try check(plan.firstSlot == 27 && plan.slot == 10 && plan.minutes == 24, "plan slot/minutes mismatch")

        // Verify balanced alternation across all 12 blocks x 4 sentence pairs.
        var todayFirst = 0, threeFirst = 0
        for block in 0 ..< plan.blocks.count {
            for pair in 0 ..< (plan.slots / 2) {
                let s0 = pair * 2, s1 = s0 + 1
                let w0: Way = (block + s0 / 2 + s0) % 2 == 0 ? .today : .three
                let w1: Way = (block + s1 / 2 + s1) % 2 == 0 ? .today : .three
                try check(w0 != w1, "block \(block) pair \(pair) uses same way twice")
                if w0 == .today { todayFirst += 1 } else { threeFirst += 1 }
            }
        }
        try check(todayFirst == 24 && threeFirst == 24, "slot order imbalance: \(todayFirst) vs \(threeFirst)")

        // Verify whispering schedule (28 items: 20 whispered, 6 lips, 2 silent smile/chew).
        try check(Item.whispers.count == 28, "whispers count \(Item.whispers.count) != 28")
        let whispered = Item.whispers.filter { $0.kind == .whispered }
        let lips = Item.whispers.filter { $0.kind == .lips }
        let silent = Item.whispers.filter { $0.kind == .silent }
        try check(whispered.count == 20, "whispered count \(whispered.count) != 20")
        for place in 0 ..< 10 {
            let pair = whispered[2 * place ..< 2 * place + 2]
            try check(Set(pair.map(\.sentence.id)).count == 1 && pair.map(\.round) == [1, 2], "whispered sentence \(place) is not read twice in a row")
            try check(pair.map(\.way) == (place % 2 == 0 ? [.today, .three] : [.three, .today]), "whispered sentence \(place) in the wrong order")
        }
        try check(lips.count == 6, "lips count \(lips.count) != 6")
        try check(silent.map(\.sentence.id) == ["smile", "chew"], "silent ids \(silent.map(\.sentence.id))")
        try check(silent.allSatisfy { $0.seconds == 15 }, "silent items must be 15s")

        // Verify normal reading schedule (10 quiet + 40 loud + 2 camera = 52 reading items).
        try check(Item.quiet.count == 10 && Item.loud.count == 40 && Item.camera.count == 2,
                  "normal reading counts \(Item.quiet.count)/\(Item.loud.count)/\(Item.camera.count)")
        print("plan: blocks=\(plan.blocks.count) minutes=\(plan.minutes) whispers=\(Item.whispers.count) normal=\(Item.quiet.count + Item.loud.count + Item.camera.count)")
    }

    private static func testSessionAndPiecesJSON(in dir: URL) throws {
        // 1. Write and decode a 28-row whispering session.json.
        let rows: [Row] = Item.whispers.enumerated().map { index, item in
            let base = "\(item.sentence.id)-\(item.kind.rawValue)-\(item.way.rawValue)"
            return Row(
                id: item.sentence.id,
                kind: item.kind,
                language: item.sentence.language,
                text: item.sentence.text,
                way: item.way,
                round: item.round,
                file: "\(base).wav",
                start: 100.0 + Double(index) * 5.0,
                apple: nil,
                appleStart: nil,
                bypassed: nil,
                film: "\(base).mov",
                pictures: [100.0 + Double(index) * 5.0, 100.033 + Double(index) * 5.0]
            )
        }
        let session = Session(
            pretend: true,
            bypassed: true,
            system: "test",
            sample: "sample.wav",
            speechLevel: -22.5,
            raisedLevel: 0,
            noiseLevel: 0,
            rows: rows
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let sessionURL = dir.appending(path: "session.json")
        try encoder.encode(session).write(to: sessionURL, options: .atomic)
        let decodedSession = try JSONDecoder().decode(Session.self, from: Data(contentsOf: sessionURL))
        try check(decodedSession.version == 2 && decodedSession.pretend, "session header mismatch")
        try check(decodedSession.rows.count == 28, "decoded session rows \(decodedSession.rows.count) != 28")
        try check(decodedSession.rows.filter { $0.kind == .whispered }.count == 20, "decoded whispered != 20")
        try check(decodedSession.rows.filter { $0.kind == .lips }.count == 6, "decoded lips != 6")
        try check(decodedSession.rows.filter { $0.kind == .silent }.map(\.id) == ["smile", "chew"], "decoded silent ids mismatch")

        // 2. Write and decode a 1-person pieces.json (PlayedSession).
        var pieces = [Piece(block: 0, slot: nil, way: .today, file: "01-sample.wav", blockStart: 1000.0, start: 1002.5, bypassed: nil)]
        for slot in 0 ..< 8 {
            let way: Way = (slot / 2 + slot) % 2 == 0 ? .today : .three
            pieces.append(Piece(
                block: 0,
                slot: slot,
                way: way,
                file: "01-\(slot)-\(way.rawValue).wav",
                blockStart: 1000.0,
                start: 1000.0 + 27.0 + Double(slot) * 10.0 + 0.1,
                bypassed: way == .three ? true : nil
            ))
        }
        let played = PlayedSession(pretend: true, system: "test", pieces: pieces)
        let piecesURL = dir.appending(path: "pieces.json")
        try encoder.encode(played).write(to: piecesURL, options: .atomic)
        let decodedPlayed = try JSONDecoder().decode(PlayedSession.self, from: Data(contentsOf: piecesURL))
        try check(decodedPlayed.version == 3 && decodedPlayed.pieces.count == 9, "decoded pieces mismatch")
        try check(decodedPlayed.pieces.filter { $0.slot == nil }.count == 1, "decoded sample piece != 1")
        try check(decodedPlayed.pieces.filter { $0.slot != nil && $0.way == .today }.count == 4, "decoded today slots != 4")
        try check(decodedPlayed.pieces.filter { $0.slot != nil && $0.way == .three }.count == 4, "decoded three slots != 4")
        print("json: session.json=28 rows pieces.json=9 pieces OK")
    }
}
