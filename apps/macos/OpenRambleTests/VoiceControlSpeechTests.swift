import DictationCore
import Foundation
import LocalASR
import XCTest

/// Optional device check with an explicit local model and only synthetic utterances.
/// No microphone, external app, ordinary dictation or change to a real preference.
@MainActor
final class VoiceControlSpeechTests: XCTestCase {
    func testGeneratedCommandsThroughMacReader() async throws {
        try await check(voices: ("Samantha", "Milena"), rates: [165, 205], prompts: [
            ("Ramble, show me Voice Lock.", "Рэмбл, покажи блокировку голоса.", .setting(.whoIsHeard)),
            ("Show me Voice Lock.", "Рамбл, покажи Voice Lock.", .setting(.whoIsHeard)),
            ("Show shortcuts.", "Открой горячие клавиши.", .settings(.shortcuts)),
            ("Show permissions.", "Покажи разрешения.", .setting(.permissions)),
            ("Ramble, switch to Everyone.", "Рамбл, слушай всех.", .hear(.everyone)),
            ("Switch to Only Me.", "Слушай только меня.", .hear(.onlyMe)),
            ("Show me the microphone.", "Покажи микрофон.", .setting(.microphone)),
            ("Open dictionary.", "Открой словарь.", .dictionary),
            ("Show privacy.", "Покажи приватность.", .settings(.privacy)),
            ("Open settings.", "Открой настройки.", .settings(.dictation)),
            ("Start recording.", "Начни запись.", .setting(.recordKeys)),
            ("Delete everything.", "Удали всё.", .setting(.everything)),
            ("Ramble, don't switch to Everyone.", "Рэмбл, не слушай всех.", nil),
            ("He said listen only to me.", "Он сказал, слушай только меня.", nil),
            ("Don’t listen only to me.", "Не слушай только меня.", nil),
            ("My team is here.", "Моя команда здесь.", nil),
        ])
    }

    // Different prompts and rates, and a different English voice. Milena is the
    // only Russian voice on the test Mac. Never use this set for tuning.
    func testDifferentPhrasingAndSimilarEverydaySentences() async throws {
        try await check(voices: ("Karen", "Milena"), rates: [155, 187], prompts: [
            ("Find Voice Lock.", "Найди блокировку голоса.", .setting(.whoIsHeard)),
            ("Ramble, open Voice Lock.", "Рэмбл, открой блокировку голоса.", .setting(.whoIsHeard)),
            ("Open shortcuts.", "Покажи сочетания клавиш.", .settings(.shortcuts)),
            ("Show me permissions.", "Открой разрешения.", .setting(.permissions)),
            ("Listen to everyone.", "Переключись на всех.", .hear(.everyone)),
            ("Only listen to me.", "Переключись на «Только я».", .hear(.onlyMe)),
            ("Ramble, find the microphone.", "Рамбл, найди микрофон.", .setting(.microphone)),
            ("Show me dictionary.", "Покажи мне словарь.", .dictionary),
            ("Open privacy.", "Открой конфиденциальность.", .settings(.privacy)),
            ("Go to settings.", "Найди настройки.", .settings(.dictation)),
            ("Turn on the camera.", "Включи камеру.", .setting(.permissions)),
            ("Learn my voice.", "Запомни мой голос.", .setting(.voice)),
            ("Listen to everyone at the table.", "Слушай всех за столом.", nil),
            ("Don’t switch to everyone here.", "Не переключайся на всех.", nil),
            ("Ramble, listen to everyone tomorrow.", "Рамбл, слушай всех завтра.", nil),
            ("He told me to switch to everyone.", "Он сказал мне переключиться на всех.", nil),
            ("I said don’t listen only to me.", "Я сказал, не слушай только меня.", nil),
            ("Ramble, only listen to me for a minute.", "Рэмбл, слушай только меня минуту.", nil),
            ("Can you listen to everyone?", "Можешь слушать всех?", nil),
            ("She listens only to me.", "Она слушает только меня.", nil),
            ("Ramble, never switch to only me.", "Рамбл, не переключайся на «Только я».", nil),
            ("We switched to everyone earlier.", "Мы переключились на всех раньше.", nil),
            ("Always listen to everyone.", "Всегда слушай всех.", nil),
            ("Just listen to me.", "Просто послушай меня.", nil),
            ("Please don’t listen to everyone.", "Пожалуйста, не слушай всех.", nil),
            ("Switch to everyone or just me?", "Переключись на всех или на меня?", nil),
            ("If I say switch to everyone.", "Если я скажу «Слушай всех».", nil),
            ("Does Ramble listen only to me?", "Рамбл слушает только меня?", nil),
        ])
    }

    private func check(
        voices: (String, String), rates: [Int], prompts: [(String, String, VoiceCommand?)]
    ) async throws {
        guard let directory = ProcessInfo.processInfo.environment["RAMBLE_COMMAND_TEST_MODEL"] else {
            throw XCTSkip("Set RAMBLE_COMMAND_TEST_MODEL to a local speech engine folder for the synthetic check")
        }
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModel(cloningFrom: URL(filePath: directory))
        harness.recognizer = LocalTranscriber(engine: OreAdapter())
        let state = harness.makeState()
        let until = ContinuousClock.now + .seconds(45)
        while !state.isEngineReady && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard state.isEngineReady else { return XCTFail("The supplied speech model did not open") }

        for (voice, isRussian) in [(voices.0, false), (voices.1, true)] {
            var exact = 0, positive = 0, negative = 0, proposedChange = 0, negativeHit = 0
            var unrecognized = 0, mode = 0, exactMode = 0, wake = 0
            var timings: [Double] = []
            for rate in rates {
                let lines = prompts.map { isRussian ? $0.1 : $0.0 }
                let audio = try synthesize(lines, in: harness.root, voice: voice, rate: rate)
                for (i, samples) in audio.enumerated() {
                    let expected = prompts[i].2
                    let start = ContinuousClock.now
                    let words = await state.recognizeGamePage(samples: samples, withVoice: false, deviceUID: nil)
                    let matches = VoiceCommand.parse(words ?? "")
                    let elapsed = start.duration(to: .now).components
                    timings.append(1_000 * Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e15)
                    if words?.isEmpty != false { unrecognized += 1 }
                    if let expected {
                        positive += 1
                        if case .hear = expected {
                            mode += 1
                            if matches.first == expected { exactMode += 1 }
                        }
                        if matches.first == expected {
                            exact += 1
                        } else if let words {
                            // Diagnostics only. Never use this looser rule in the app.
                            let tail = words.split(whereSeparator: \.isWhitespace).dropFirst().joined(separator: " ")
                            if VoiceCommand.parse(tail).first == expected { wake += 1 }
                        }
                    } else {
                        negative += 1
                        if !matches.isEmpty { negativeHit += 1 }
                    }
                    if let first = matches.first, case .hear = first, first != expected { proposedChange += 1 }
                }
            }
            print("Generated \(isRussian ? "RU" : "EN") exact \(exact)/\(positive), negative suggestions \(negativeHit)/\(negative), incorrect switch proposals \(proposedChange)")
            let sorted = timings.sorted()
            let median = (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
            print("Generated switch matches \(exactMode)/\(mode), empty \(unrecognized), possible name misses \(wake)")
            print("Generated local reader median \(Int(median)) ms, max \(Int(sorted.last ?? 0)) ms")
            XCTAssertEqual(proposedChange, 0)
        }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertFalse(state.voiceLockEnabled)
    }

    // System voice startup is the slowest part of this optional probe.
    // Overlap at most three independent files and retain only their samples.
    private func synthesize(_ lines: [String], in root: URL, voice: String, rate: Int) throws -> [[Float]] {
        var audio: [[Float]] = []
        for offset in stride(from: 0, to: lines.count, by: 3) {
            var batch: [(Process, URL)] = []
            defer {
                for (speech, file) in batch {
                    if speech.isRunning { speech.terminate() }
                    try? FileManager.default.removeItem(at: file)
                }
            }
            for (index, line) in lines.dropFirst(offset).prefix(3).enumerated() {
                let file = root.appending(path: "generated-\(index).aiff")
                let speech = Process()
                speech.executableURL = URL(filePath: "/usr/bin/say")
                speech.arguments = ["-o", file.path, "-v", voice, "-r", String(rate), line]
                try speech.run()
                batch.append((speech, file))
            }
            for (speech, file) in batch {
                speech.waitUntilExit()
                guard speech.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
                audio.append(try AudioFileReader().samples(from: file))
            }
        }
        return audio
    }
}
