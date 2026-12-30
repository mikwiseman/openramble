import DictationCore
import Foundation
import LocalASR
import XCTest

// Run in OpenRambleTests on Apple silicon. No weights or downloads needed.
@MainActor
final class RemovedReaderTests: XCTestCase {
    func testRemovedEnglishCannotReturnLateWordsOrSilenceAfterReinstall() async throws {
        #if !arch(arm64)
        throw XCTSkip("Second readers require Apple silicon")
        #else
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let models = try AppPaths(root: harness.root).models()
        let folder = OreSecondEar.folder(inModels: models)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = ModelManifest.File(path: "test.gguf", byteCount: 1, sha256: String(repeating: "0", count: 64))
        let url = folder.appending(path: file.path)
        let ears = SecondEars()
        ears.memory = 24 << 30
        ears.isEnabled = true
        var next = ScriptedSecondEar()
        ears.makeEar = { _, file in
            next.file = file
            return next
        }
        ears.open([SecondEarModel(language: .english, files: [file], manifest: nil)],
                  in: models, downloader: harness.downloader)
        try Data([0]).write(to: url)
        await ears.refresh()
        for text in ["old words", ""] {
            let old = next
            let hold = AsyncStream<Void>.makeStream()
            defer { hold.continuation.finish() }
            old.text = text
            old.waitForAnswer = hold.stream
            let read = try XCTUnwrap(ears.readers[.english])
            let pending = Task { await read([0], "keep this") }
            let before = old.readings
            for _ in 0..<12_000 where old.readings == before { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(old.readings, before + 1)
            try FileManager.default.removeItem(at: url)
            await ears.refresh()
            XCTAssertNil(ears.readers[.english])
            next = ScriptedSecondEar()
            next.text = "fresh words"
            try Data([0]).write(to: url)
            await ears.refresh()
            hold.continuation.finish()
            let late = await pending.value
            XCTAssertNil(late, "The removed English reader must no longer change this take")
            let current = try XCTUnwrap(ears.readers[.english])
            let fresh = await current([0], "another take")
            XCTAssertEqual(fresh, "fresh words")
        }
        #endif
    }
}
