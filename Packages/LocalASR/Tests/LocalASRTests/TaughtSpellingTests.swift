import DictationCore
import LocalASR
import XCTest

final class TaughtSpellingTests: XCTestCase {
    // The tiny model made by engine/tests/saying_model.py always hears the
    // same sentence. Six of its words are candidates for respelling.
    @MainActor
    func testFromSoundToDictionaryOnOneOpenSession() async throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let transcriber = LocalTranscriber(engine: OreAdapter(threadCount: 1, gpuEnabled: false))
        try await transcriber.prepare(modelDirectory: root.appendingPathComponent("engine/tests"))
        var state: UInt32 = 1
        let samples: [Float] = (0..<48_000).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 16) / 65_536 * 0.4 - 0.2
        }
        let entry = DictionaryReplacement(spoken: "клод", written: "Claude")
        let snippet = VoiceSnippet(trigger: "Скрам", expansion: "https://meet.example/scrum")
        await transcriber.setVocabulary([entry.written])
        await transcriber.setTaught(TaughtForm.forms(for: [entry], snippets: [snippet]))
        let heard = try await transcriber.transcribe(samples: samples)
        XCTAssertTrue(heard.text.contains("на скрам в"))
        let pipeline = TextPipeline(replacements: [entry], snippets: [snippet])
        XCTAssertEqual(pipeline.process(heard.text).text,
                       "Time покажи Claude и digital у Claude на https://meet.example/scrum в real")

        await transcriber.setVocabulary([])
        await transcriber.setTaught([])
        let again = try await transcriber.transcribe(samples: samples)
        XCTAssertEqual(again.text, "time покажи cloud и digital у Cloud на scrum в real")

        // Carry the cut across the actor and queue, then forget it again.
        let across = TaughtForm("реал тайм", takesEndings: false)
        await transcriber.setTaught([across])
        let first = try await RecognitionCut.$current.withValue(RecognitionCut(after: true)) {
            try await transcriber.transcribe(samples: samples)
        }
        let last = try await RecognitionCut.$current.withValue(RecognitionCut(before: true)) {
            try await transcriber.transcribe(samples: samples)
        }
        XCTAssertEqual(first.text, "time покажи cloud и digital у Cloud на scrum в реал")
        XCTAssertEqual(last.text, "тайм покажи cloud и digital у Cloud на scrum в real")
        let whole = try await transcriber.transcribe(samples: samples)
        XCTAssertEqual(whole.text, again.text)
    }
}
