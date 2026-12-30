import DictationCore
import XCTest

/// Explicit enrollment from saved dictations, independent of opening the Voice page.
@MainActor
final class OwnerVoiceInAppTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
    }

    override func tearDown() async throws { harness.tearDown() }

    func testTheVoiceComesFromTheDictationsAndTheLockIsOn() async throws {
        let state = try await launch(dictations: 14)
        XCTAssertFalse(state.knowsVoice)

        state.learnVoiceFromDictations()

        try await wait { state.voiceLockTeachingState == .completed }
        XCTAssertTrue(state.knowsVoice)
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertTrue(state.isVoiceFromDictations, "the page says where the voice is from")
        XCTAssertFalse(state.writeOnlyMe(true), "nothing is left to read aloud")
        XCTAssertNotNil(harness.makeState().voiceLockProfile, "and it is on the disk")

        state.resetVoiceLockTeachingUI()
        XCTAssertFalse(state.isVoiceFromDictations, "said once, and only on that page")
        XCTAssertTrue(state.knowsVoice)
    }

    func testAFewDictationsLeaveTheLineToBeRead() async throws {
        let state = try await launch(dictations: 9)
        state.learnVoiceFromDictations()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(state.voiceLockTeachingState, .idle)
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.voiceLockEnabled)
    }

    /// Every take sounds like somebody else: no voice is anybody's.
    func testDictationsOfManyPeopleTeachNothing() async throws {
        let asked = Counter()
        let state = try await launch(dictations: 14)
        state.voiceOfSound = { _ in
            let person = await asked.next()
            var voice = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
            voice[person] = 1
            return voice
        }
        state.learnVoiceFromDictations()
        try await wait { await asked.count == 14 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.voiceLockEnabled)
        XCTAssertEqual(state.voiceLockTeachingState, .idle)
    }

    /// Leaving the page ends it: nothing is learned behind the person's back.
    func testLeavingThePageLearnsNothing() async throws {
        let state = try await launch(dictations: 14)
        state.learnVoiceFromDictations()
        state.resetVoiceLockTeachingUI()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.voiceLockEnabled)
    }

    /// Whether the page closes or Start is pressed in the middle of the first
    /// dictation: the others are not opened any more.
    func testLeavingInTheMiddleOfADictationOpensNoOther() async throws {
        let asked = Counter(), ended = Counter()
        let state = try await launch(dictations: 14)
        state.voiceOfSound = { _ in
            _ = await asked.next()
            for _ in 0..<12_000 where !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            _ = await ended.next()
            return [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        }
        for (times, leave) in [state.resetVoiceLockTeachingUI, state.stopVoiceLockTeaching].enumerated() {
            state.learnVoiceFromDictations()
            try await wait { await asked.count == times + 1 }
            leave()
            try await wait { await ended.count == times + 1 }
            try await Task.sleep(for: .milliseconds(200))
            let opened = await asked.count
            XCTAssertEqual(opened, times + 1)
            XCTAssertFalse(state.knowsVoice)
            XCTAssertFalse(state.voiceLockEnabled)
            XCTAssertFalse(state.isVoiceFromDictations)
        }
    }

    /// A dictation that Voice Lock cut words out of had somebody else in it,
    /// and one without words may be no voice at all.
    func testOnlyDictationsOfOnePersonAreListenedTo() async throws {
        let state = try await launch(dictations: 14, of: { index in
            (text: index == 0 ? "" : "Something said.", lock: index == 1 ? "mic" : nil)
        })
        XCTAssertEqual(state.history.count, 14)
        XCTAssertEqual(state.soundsOfTheOwner().count, 12)
    }

    func testHeldIncompleteAndBlankTakesCannotTeachTheOwner() async throws {
        let state = try await launch(dictations: 4)
        state.history = state.history.enumerated().map { index, entry in
            HistoryEntry(
                id: entry.id, date: entry.date, text: index == 2 ? " \n " : entry.text,
                audioFileName: entry.audioFileName, isUnfinished: index == 1, isOtherVoice: index == 0
            )
        }
        XCTAssertEqual(state.soundsOfTheOwner().map(\.lastPathComponent), ["take-3.wav"])
    }

    func testDeletingASourceCancelsAnOwnerScanBeforeItCanSave() async throws {
        try await checkInterruptedScan { state in state.deleteHistoryEntries([state.history[0].id]) }
    }

    func testClearingHistoryCancelsAnOwnerScanBeforeItCanSave() async throws {
        try await checkInterruptedScan { state in state.clearHistory() }
    }

    func testChangingToNeverCancelsAnOwnerScanBeforeItCanSave() async throws {
        try await checkInterruptedScan { state in state.historyRetention = .never }
    }

    /// All ten sounds are already in memory. Deleting even the first one must
    /// invalidate the result, including when the last embedding arrives late.
    private func checkInterruptedScan(_ change: (AppState) -> Void) async throws {
        let state = try await launch(dictations: 10)
        let calls = Counter()
        let (hold, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        state.voiceOfSound = { _ in
            if await calls.next() == 9 { for await _ in hold { break } }
            return [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        }
        state.learnVoiceFromDictations()
        let pending = try XCTUnwrap(state.voiceLockTeachingTask)
        try await wait { await calls.count == 10 }
        change(state)
        release.finish()
        await pending.value

        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(state.voiceLockTeachingTask)
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.voiceLockEnabled)
        XCTAssertFalse(state.isVoiceFromDictations)
        XCTAssertNil(harness.makeState().voiceLockProfile)
    }

    func testHistoryChangesLeaveALiveLessonAlone() async throws {
        let state = try await launch(dictations: 1)
        let (hold, release) = AsyncStream.makeStream(of: Void.self)
        let live = Task { for await _ in hold { break } }
        state.voiceLockTeachingTask = live
        state.deleteHistoryEntries([state.history[0].id])
        XCTAssertFalse(live.isCancelled)
        XCTAssertNotNil(state.voiceLockTeachingTask)
        release.finish()
        await live.value
        state.resetVoiceLockTeachingUI()
    }

    /// Teaching Voice Lock again replaces the saved voice and must also clear
    /// remembered `usualVoices` entries for other microphones, just as
    /// "Delete my voice" does.
    func testReteachingVoiceClearsRememberedUsualVoicesForOtherMicrophones() throws {
        let state = harness.makeState()
        let required = state.voiceLockGate.requiredEnrolledSeconds
        let embedding = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        let desk = VoiceLockProfile(
            embedding: embedding,
            enrolledSeconds: required,
            sampleCount: 1,
            enrolledDeviceUID: "desk"
        )
        XCTAssertTrue(state.saveVoice(desk))
        state.voiceLockEnabled = true

        let stored: [String: UsualVoice] = [
            "desk": UsualVoice(of: desk.updatedAt),
            "other-mic": UsualVoice(of: desk.updatedAt),
        ]
        let usualStore = try XCTUnwrap(state.usualVoicesStore)
        state.usualVoices = stored
        XCTAssertFalse(usualStore.load().isEmpty)
        XCTAssertNil(harness.defaults.object(forKey: AppState.usualVoicesKey))

        // Partial teaching in progress does not replace the voice or clear usualVoices yet.
        let partial = VoiceLockProfile(
            embedding: embedding,
            enrolledSeconds: required / 2,
            sampleCount: 1,
            enrolledDeviceUID: "headset"
        )
        XCTAssertTrue(state.saveVoice(partial))
        XCTAssertFalse(usualStore.load().isEmpty)

        // Completing re-teaching replaces all microphones and clears remembered usualVoices.
        let retaught = VoiceLockProfile(
            embedding: embedding,
            enrolledSeconds: required,
            sampleCount: 1,
            enrolledDeviceUID: "headset"
        )
        XCTAssertTrue(state.saveVoice(retaught))
        XCTAssertTrue(usualStore.load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: usualStore.fileURL.path))
        XCTAssertNil(harness.defaults.object(forKey: AppState.usualVoicesKey))
        XCTAssertEqual(Array(state.voiceLockProfiles.keys), ["headset"])
    }

    // MARK: - Helpers

    private actor Counter {
        private(set) var count = 0
        func next() -> Int {
            defer { count += 1 }
            return count
        }
    }

    /// A Mac with this many dictations of five seconds, all in one voice.
    private func launch(
        dictations: Int,
        of make: (Int) -> (text: String, lock: String?) = { _ in ("Something said.", nil) }
    ) async throws -> AppState {
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sound = MadeUpVoice.wav([Self.hum])
        let entries = try (0..<dictations).map { index in
            let name = "take-\(index).wav"
            try sound.write(to: folder.appending(path: name))
            let (text, lock) = make(index)
            return HistoryEntry(
                date: Date(timeIntervalSinceNow: -Double(index) * 60), text: text, audioFileName: name,
                durationSeconds: 5, voiceLockDeviceKey: lock
            )
        }
        try JSONEncoder().encode(entries).write(to: folder.appending(path: "history.json"))
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.diarizationModelState.isReady)
        state.voiceOfSound = { _ in [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension) }
        return state
    }

    /// As clean as a voice has to be to teach.
    private static let hum: [Float] = (0..<5 * MadeUpVoice.rate).map { index in
        let turn = 2 * Double.pi * 160 * Double(index) / Double(MadeUpVoice.rate)
        return Float(0.2 * (0.75 * sin(turn) + 0.25 * sin(2 * turn)))
    }

    private func wait(file: StaticString = #filePath, line: UInt = #line, until done: () async -> Bool) async throws {
        // Longer than it should need: a busy build machine is not a fault.
        for _ in 0..<12_000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("it did not happen", file: file, line: line)
    }
}
