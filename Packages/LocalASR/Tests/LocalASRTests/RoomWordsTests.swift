import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Out of a quiet room the model now and then writes a sentence that nobody said.
/// It is unsure of it, and of quiet speech it is not.
final class RoomWordsTests: XCTestCase {
    func testASentenceOutOfAQuietRoomIsLeftOutOfAMeetingAndSpeechStays() async throws {
        let quiet = [Float](repeating: 0.01, count: 160_000), door = [Float](repeating: 0.2, count: 3_200)
        let voice = [Float](repeating: 0.2, count: 16_000)
        let cases: [(text: String, certainty: Double, samples: [Float], stays: Bool)] = [
            ("la próxima caja negra", 0.6, quiet, false),
            ("la próxima caja negra", 0.6, quiet + door + quiet, false),
            ("the next black box", 0.8, quiet, true),
            ("the next black box", 0.6, quiet + voice, true),
            ("that's it", 0.6, quiet, true),
        ]
        for (text, certainty, samples, stays) in cases {
            let transcriber = LocalTranscriber(engine: Engine(text: text, certainty: certainty))
            try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: "/unused"))
            let heard = try await transcriber.transcribe(samples: samples, shouldYield: { false })
            XCTAssertEqual(heard.text, stays ? text : "", "\(text) \(certainty)")
        }
    }

    private actor Engine: DirectedASREngineAdapting {
        let text: String, certainty: Double

        init(text: String, certainty: Double) { (self.text, self.certainty) = (text, certainty) }

        func loadModels(from directory: URL) async throws {}
        func unload() async {}

        func transcribe(samples: [Float]) async throws -> ASRResult {
            ASRResult(text: text, audioDuration: 1, processingDuration: 0.1)
        }

        func transcribe(
            batch: [[Float]], timestamps: Bool, shouldYield: @escaping @Sendable () -> Bool
        ) async throws -> [Result<ASRResult, ASREngineError>] {
            try await transcribe(batch: batch, timestamps: timestamps, speakerConditioning: nil, marks: true,
                                 certainty: false, isDictation: true, shouldYield: shouldYield)
        }

        func transcribe(
            batch: [[Float]], timestamps: Bool, speakerConditioning: SpeakerConditioning?, marks: Bool,
            certainty: Bool, isDictation: Bool, shouldYield: @escaping @Sendable () -> Bool
        ) async throws -> [Result<ASRResult, ASREngineError>] {
            let words = !timestamps ? [] : text.split(separator: " ").enumerated().map {
                ASRResult.Word(text: String($1), start: Double($0), end: Double($0) + 0.5,
                               confidence: certainty ? self.certainty : nil)
            }
            return batch.map { _ in .success(ASRResult(text: text, words: words, audioDuration: 1, processingDuration: 0.1)) }
        }
    }
}
