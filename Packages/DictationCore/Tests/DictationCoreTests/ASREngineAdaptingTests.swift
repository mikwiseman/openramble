import XCTest
@testable import DictationCore

/// Mock the engine for pure logic tests.
///
/// The existence of this mock is the meaning of the protocol: no test in
/// DictationCore should have to pull in the inference runtime and load a model.
actor MockASREngine: ASREngineAdapting {
    private(set) var loadedDirectory: URL?
    private(set) var transcribeCallCount = 0
    private(set) var isLoaded = false

    var resultToReturn: ASRResult = ASRResult(
        text: "\u{0442}\u{0435}\u{0441}\u{0442}",
        audioDuration: 1,
        processingDuration: 0.01
    )
    var errorToThrow: ASREngineError?

    func loadModels(from directory: URL) async throws {
        if let errorToThrow { throw errorToThrow }
        loadedDirectory = directory
        isLoaded = true
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        transcribeCallCount += 1
        if let errorToThrow { throw errorToThrow }
        guard isLoaded else { throw ASREngineError.modelsNotLoaded }
        return resultToReturn
    }

    func unload() async {
        isLoaded = false
    }

    func setError(_ error: ASREngineError?) { errorToThrow = error }
    func setResult(_ result: ASRResult) { resultToReturn = result }
}

final class ASREngineAdaptingTests: XCTestCase {
}
