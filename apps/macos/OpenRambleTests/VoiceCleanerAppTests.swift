import DictationCore
import LocalASR
import os
import SwiftUI
import XCTest

/// Verifies every point of Job 3 in the Mac app layer:
/// 1. Owner 192 numbers learned from first 10 s of the lesson, stored beside voice print,
///    deleted with it, and never learned from dictations.
/// 2. Live marks while speaking: costs nothing before `VoiceCleaning.shouldStart`; once
///    triggered, calls `begin(owner, 2, 1, 2)` with all sound so far then each new piece.
/// 3. Key-up flow: plain empty stops; share < 0.20 keeps plain without `finish`; otherwise
///    `finish` -> `LocalTranscriber.levelled` -> marks & likeness -> Voice 5.1 with Lock ->
///    `VoiceCleaning.shouldUseCleaned`.
/// 4. Failure or > 1.5 s post-key-up timeout types plain text without losing dictation.
/// 5. SecondEar hears cleaned sound iff cleaned reading is used, else plain sound.
/// 6. Kept recording in History stays plain; cleaned sound is never written to disk.
/// 7. With the hidden setting `cleansOtherVoices` off: zero file reads, zero memory, zero threads.
/// Plus concurrency edge cases: key-up mid-`begin()`, Escape cancel, immediate second take,
/// and Voice Lock profile deletion mid-enrollment / mid-take.
@MainActor
final class VoiceCleanerAppTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.activeInputDeviceUIDOverride = { _ in "TestMic" }
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testExperimentalReadingsStayOffEvenWithVoiceLock() async throws {
        let state = try await enrolledState(enabled: true)
        acceptEveryCleaning(state)
        let take = try XCTUnwrap(state.voiceCleanerSource()?.startTake())
        defer { take.cancel() }

        XCTAssertFalse(harness.defaults.bool(forKey: AppState.streamLongTakesKey))
        XCTAssertFalse(take.readsWordlessTakes)
        // Listening for the person by parts of the take came on in build 142.
        XCTAssertEqual(LeadingEnglishSource(read: { _, _ in nil }).door, .early)
        XCTAssertFalse(state.readsMyLips)
        let camera = state.eyesTakeSource()
        XCTAssertNil(camera)
        XCTAssertNil(camera?.englishHelper)
    }

    // MARK: - Point 7: Off means off (no file read, no memory, no thread)

    func testOffMeansOffNoFileReadNoMemoryNoThread() async throws {
        let probes = Counter()
        let constructions = Counter()
        let state = try await enrolledState(enabled: false)
        state.locateVoiceCleanerFile = { _ in
            probes.increment()
            return URL(fileURLWithPath: "/tmp/should-never-be-looked-at.bin")
        }
        state.makeVoiceCleaner = { url in
            constructions.increment()
            return ScriptedCleaner(file: url)
        }

        await state.refreshModelState()
        XCTAssertFalse(state.cleansOtherVoices)
        XCTAssertNil(state.voiceCleaners)
        XCTAssertNil(state.voiceCleanerSource())
        XCTAssertEqual(probes.value, 0, "must not probe for cleaner file while off")
        XCTAssertEqual(constructions.value, 0, "must not allocate cleaner or queue while off")

        state.learnVoiceCleanerOwnerIfEnabled(from: [Float](repeating: 0.1, count: 16_000))
        XCTAssertEqual(constructions.value, 0)

        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Plain text")
        XCTAssertEqual(probes.value, 0)
        XCTAssertEqual(constructions.value, 0)
        XCTAssertNil(state.voiceCleaners)
    }

    /// Asking `AppPaths` for a folder looks at the disk. The names that the
    /// cleaner needs come from what is open already, so that the start of the app
    /// looks no more often than without it.
    func testStartOfTheAppLooksAtNoFolderForTheCleaner() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: sources.appending(path: "OpenRamble/AppState.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "voiceCleanerOwnerStore = VoiceCleanerOwnerStore("))
        let folder = try XCTUnwrap(source.range(of: "cleanerModelsFolder = ", range: start.upperBound..<source.endIndex))
        let names = source[start.lowerBound..<source.lineRange(for: folder).upperBound]
        XCTAssertFalse(names.contains("paths."), String(names))
    }

    // MARK: - Point 1: Owner 192 numbers learned, kept beside voiceprint, deleted with it

    func testOwnerLearnedFromFirstTenSecondsSavedBesideVoicePrintAndDeletedWithIt() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: false)
        let ownerFile = try AppPaths(root: harness.root).support()
            .appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownerFile.path))

        // Pass 12 seconds of sample; only the first 10 seconds (160,000 samples) must be passed.
        let sample12s = Self.makeTone(seconds: 12)
        state.learnVoiceCleanerOwnerIfEnabled(from: sample12s)
        try await waitUntil { FileManager.default.fileExists(atPath: ownerFile.path) }

        XCTAssertEqual(cleaner.ownerSampleCounts, [OreVoiceCleaner.maximumOwnerSamples])
        XCTAssertEqual(state.voiceCleanerOwnerStore?.load()?.embedding.count, VoiceCleanerOwner.dimension)

        // Turn hidden setting OFF, then reset Voice Lock: 192 numbers must still be deleted with it.
        harness.defaults.set(false, forKey: AppState.cleansOtherVoicesKey)
        state.resetVoiceLockProfile()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownerFile.path))
        XCTAssertNil(state.voiceLockProfile)
        XCTAssertNil(state.voiceCleanerOwnerStore?.load())
    }

    /// Dictations never teach the cleaner: somebody else may be in them. Who
    /// taught Voice Lock before gets no cleaner until it is taught again.
    func testDictationsNeverTeachTheCleaner() async throws {
        try putDictationsInHistory()
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: false)
        state.voiceOfSound = { _ in Self.ownerVoiceprint }
        await state.refreshModelState()
        await state.cleanerOwnerTask?.value

        XCTAssertNil(state.cleanerOwnerTask, "nothing may be learned from dictations")
        XCTAssertEqual(cleaner.ownerSampleCounts, [])
        XCTAssertNil(state.voiceCleanerOwnerStore?.load())
    }

    /// Who taught Voice Lock before the cleaner came, or had it learned from the
    /// dictations, is told in Settings that one lesson is missing, and only then.
    func testSettingsAskForTheLessonThatTheCleanerLacks() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: false)
        state.refreshCleanerNeedsLesson()
        XCTAssertTrue(state.cleanerNeedsLesson)

        state.voiceLockEnabled = false
        state.refreshCleanerNeedsLesson()
        XCTAssertFalse(state.cleanerNeedsLesson, "everyone is written, so nobody is taken out")
        state.voiceLockEnabled = true
        harness.defaults.set(false, forKey: AppState.cleansOtherVoicesKey)
        state.refreshCleanerNeedsLesson()
        XCTAssertFalse(state.cleanerNeedsLesson, "the cleaner is off")
        harness.defaults.set(true, forKey: AppState.cleansOtherVoicesKey)
        state.locateVoiceCleanerFile = { _ in nil }
        state.refreshCleanerNeedsLesson()
        XCTAssertFalse(state.cleanerNeedsLesson, "a lesson does not help without the file")
        state.locateVoiceCleanerFile = { _ in cleaner.file }

        // Not while the lesson that was just read is worked on, nor after it.
        cleaner.holdOwner = true
        state.learnVoiceCleanerOwnerIfEnabled(from: Self.makeTone(seconds: 10))
        try await waitUntil { cleaner.ownerInFlight }
        state.refreshCleanerNeedsLesson()
        XCTAssertFalse(state.cleanerNeedsLesson)
        cleaner.releaseOwner()
        try await waitUntil { state.cleanerOwnerTask == nil }
        XCTAssertNotNil(state.voiceCleanerOwnerStore?.load())
        XCTAssertFalse(state.cleanerNeedsLesson)

        state.resetVoiceLockProfile()
        state.refreshCleanerNeedsLesson()
        XCTAssertFalse(state.cleanerNeedsLesson, "an unknown voice is taught first")
    }

    /// The line is in the row "My voice", and its button beside it. With a folder in
    /// RAMBLE_WINDOW_PICTURES a picture of it is kept.
    func testTheRowOfTheVoiceShowsTheMissingLesson() async throws {
        let language = L10n.shared.language
        L10n.shared.language = .english
        defer { L10n.shared.language = language }
        let state = try await enrolledState(
            enabled: true, cleaner: ScriptedCleaner(file: cleanerURL()), preSaveOwner: false
        )
        func line(_ name: String) throws -> String {
            let row = NSHostingView(rootView: VoiceRow(state: state, window: WindowModel())
                .padding(24)
                .frame(width: 720)
                .background(Bauspiel.Palette.ground)
                .environment(\.windowShape, WindowShape(width: 1_080, isListHidden: nil, page: .settings))
                .followingInterfaceLanguage())
            row.frame.size = row.fittingSize
            row.layoutSubtreeIfNeeded()
            if let folder = ProcessInfo.processInfo.environment["RAMBLE_WINDOW_PICTURES"], !folder.isEmpty {
                let picture = try XCTUnwrap(row.bitmapImageRepForCachingDisplay(in: row.bounds))
                row.cacheDisplay(in: row.bounds, to: picture)
                try picture.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appending(path: "voice-row-\(name).png"))
            }
            return VoiceRow(state: state, window: WindowModel()).hint
        }
        let missing = L10n.mac("To leave out other voices, Ramble needs to hear you read once more. It takes 15 seconds.")
        // Shown on a page, the row looks for itself. So the line is read before it is.
        XCTAssertNotEqual(VoiceRow(state: state, window: WindowModel()).hint, missing)
        state.refreshCleanerNeedsLesson()
        XCTAssertEqual(try line("needs-lesson"), missing)
    }

    /// A lesson that is still being worked on is not pushed aside by a look at
    /// the models.
    func testALookAtTheModelsLeavesTheLessonAlone() async throws {
        try putDictationsInHistory()
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.holdOwner = true
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: false)
        state.voiceOfSound = { _ in Self.ownerVoiceprint }
        state.learnVoiceCleanerOwnerIfEnabled(from: Self.makeTone(seconds: 12))
        try await waitUntil { cleaner.ownerInFlight }
        await state.refreshModelState()
        cleaner.releaseOwner()
        await state.cleanerOwnerTask?.value

        XCTAssertEqual(cleaner.ownerSampleCounts, [OreVoiceCleaner.maximumOwnerSamples])
        XCTAssertNotNil(state.voiceCleanerOwnerStore?.load())
    }

    // MARK: - Point 2 & 3: Live marks gating, begin(owner, 2, 1, 2), levelling, and Job 2 decision

    func testBeforeThresholdCostsNothingAndOnceTriggeredStreamsAllSoFarThenNewPieces() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)

        // First mark check (< 0.20 share) must NOT open a cleaner take; second check (>= 0.20) MUST.
        let markCalls = Counter()
        state.cleanerMarksOfSound = { samples, _ in
            let call = markCalls.increment()
            if call == 1 && samples.count < 24_000 {
                return Self.marks(voiced: 12, other: 1) // 1/12 < 0.20 -> do not start
            }
            return Self.marks(voiced: 15, other: 4) // 4/15 >= 0.20 -> start!
        }
        state.cleanerLikenessOfSound = { samples, _ in
            // Cleaned audio has distinct marker value 0.77.
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.65) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned owner words", audioDuration: 3, processingDuration: 0.01, usedSpeakerConditioning: true)
        }

        let audio = Self.makeTone(seconds: 3)
        await harness.capture.setBufferedSamples(audio)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }

        // First 1.0 s -> mark check #1 says don't start yet.
        await harness.capture.emitLiveAudio(Array(audio[0..<16_000]))
        try await waitUntil { markCalls.value >= 1 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(cleaner.begunTakes.count, 0, "must cost nothing before Job 2 triggers")

        // Next 0.5 s -> mark check #2 triggers begin(owner, 2, 1, 2) with all 24,000 samples so far.
        await harness.capture.emitLiveAudio(Array(audio[16_000..<24_000]))
        try await waitUntil { cleaner.begunTakes.count == 1 }
        let params = try XCTUnwrap(cleaner.begunParams.first)
        XCTAssertEqual(params.piece, 2)
        XCTAssertEqual(params.after, 1)
        XCTAssertEqual(params.threads, 2)
        XCTAssertEqual(params.ownerCount, VoiceCleanerOwner.dimension)

        // Subsequent 0.5 s piece is fed directly to the running take.
        await harness.capture.emitLiveAudio(Array(audio[24_000..<32_000]))
        let runningTake = try XCTUnwrap(cleaner.begunTakes.first)
        try await waitUntil { runningTake.heardCount == 32_000 }

        // Key-up feeds ONLY the remaining tail (16,000 samples), total = 48,000.
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertEqual(runningTake.totalFedAtFinish, 48_000)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Cleaned owner words"])
    }

    /// Three microphones: the take is heard with the first one and finished with
    /// their joined sound. What was cleaned while the person spoke is good for it.
    func testATakeFinishedWithTheJoinedSoundIsNotCleanedAgain() async throws {
        let (begun, fed) = try await finish(Self.makeTone(seconds: 3).enumerated().map { $1 * 0.9 + ($0 % 3 == 0 ? 0.05 : 0) })
        XCTAssertEqual(begun, 1)
        XCTAssertEqual(fed, 48_000)
    }

    /// The joiner goes by the voice. Whoever hasn't taught it, or has Voice Lock off, keeps one microphone.
    func testTheMicrophonesAreJoinedOnlyForAVoiceThatIsTaught() async throws {
        let state = try await enrolledState(enabled: false)
        let threeMic = OreThreeMicProvider(isEnabled: { true })
        XCTAssertFalse(threeMic.isEnabled())
        state.threeMicProvider = threeMic
        XCTAssertTrue(threeMic.isEnabled())
        state.voiceLockEnabled = false
        XCTAssertFalse(threeMic.isEnabled())
        state.voiceLockEnabled = true
        XCTAssertTrue(threeMic.isEnabled())
        let taught = state.voiceLockProfiles
        state.voiceLockProfiles = [:]
        XCTAssertFalse(threeMic.isEnabled())
        state.voiceLockProfiles = taught
        XCTAssertTrue(threeMic.isEnabled())
        let off = OreThreeMicProvider(isEnabled: { false })
        state.threeMicProvider = off
        XCTAssertFalse(off.isEnabled(), "the switch still decides")
    }

    /// Live three microphones: the cleaner hears the joined stream live and only
    /// finishes the final 96 ms tail at key release (same 1 take as one mic),
    /// while Voice Lock's live marks are forwarded straight into the joiner.
    func testLiveThreeMicStreamHasSameCleanerCallsAsOneMicAndForwardsVoiceLockMarks() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        let threeMic = OreThreeMicProvider(isEnabled: { true })
        let forwarded = OSAllocatedUnfairLock<[(firstStep: Int, steps: Int)]>(initialState: [])
        state.threeMicProvider = threeMic

        // The cleaned sound begins with 0.77 and has more steps than the recorded one.
        state.cleanerMarksOfSound = { samples, _ in
            Self.marks(voiced: samples.first.map { abs($0 - 0.77) < 0.01 } == true ? 20 : 15, other: 4)
        }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.65) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned owner words", audioDuration: 3, processingDuration: 0.01, usedSpeakerConditioning: true)
        }

        let joinedAudio = Self.makeTone(seconds: 3)
        let livePrefixCount = joinedAudio.count - ThreeMicSettings.liveLatencySamples16k
        await harness.capture.setBufferedSamples(joinedAudio)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        let running = await harness.capture.session
        let session = try XCTUnwrap(running)
        threeMic.registerLiveMarkConsumer(for: session) { firstStep, fddt in
            forwarded.withLock { $0.append((firstStep, fddt.count / 4)) }
        }
        await harness.capture.emitLiveAudio(Array(joinedAudio[0..<24_000]))
        try await waitUntil { cleaner.begunTakes.count == 1 }
        await harness.capture.emitLiveAudio(Array(joinedAudio[24_000..<livePrefixCount]))
        try await waitUntil { cleaner.begunTakes.first?.heardCount == livePrefixCount }

        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertEqual(cleaner.begunTakes.count, 1, "no second cleaner take after key release")
        XCTAssertEqual(cleaner.begunTakes.first?.totalFedAtFinish, joinedAudio.count)
        let pushed = forwarded.withLock { $0 }
        XCTAssertFalse(pushed.isEmpty, "existing live Voice Lock marks must forward to the live joiner")
        XCTAssertEqual(pushed.first?.firstStep, 0)
        XCTAssertEqual(Set(pushed.map(\.steps)), [15], "the cleaned sound steered the microphones")
        threeMic.unregisterLiveMarkConsumer(for: session)
    }

    /// A cancelled or late live Voice Lock lookup from take A must never
    /// deliver marks to take B after rapid restart.
    func testCancelledLiveMarkLookupFromOldTakeNeverSteersNewTake() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        // The fake transcriber has no local model. Supply the reader
        // required to create the cleaner, as in the live-stop test below.
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "owner", audioDuration: 2, processingDuration: 0.01)
        }
        let threeMic = OreThreeMicProvider(isEnabled: { true })
        state.threeMicProvider = threeMic

        let resumeOldMark = OSAllocatedUnfairLock<CheckedContinuation<[Float]?, Never>?>(initialState: nil)
        let callIndex = Counter()
        state.cleanerMarksOfSound = { _, _ in
            if callIndex.increment() == 1 {
                return await withCheckedContinuation { continuation in
                    resumeOldMark.withLock { $0 = continuation }
                }
            }
            return Self.marks(voiced: 12, other: 0)
        }

        let source = try XCTUnwrap(state.voiceCleanerSource())
        let sessionA = DictationSessionID()
        let takeA = try XCTUnwrap(source.startTake(session: sessionA))
        let rowsA = OSAllocatedUnfairLock<[Float]>(initialState: [])
        threeMic.registerLiveMarkConsumer(for: sessionA) { _, fddt in
            rowsA.withLock { $0.append(contentsOf: fddt) }
        }
        takeA.hear(Self.makeTone(seconds: 2))
        try await waitUntil { resumeOldMark.withLock { $0 != nil } }

        // Take A ends & is cancelled while its non-cancellable lookup is still in flight;
        // take B immediately registers on the shared provider.
        takeA.cancel()
        threeMic.unregisterLiveMarkConsumer(for: sessionA)
        let sessionB = DictationSessionID()
        let rowsB = OSAllocatedUnfairLock<[Float]>(initialState: [])
        threeMic.registerLiveMarkConsumer(for: sessionB) { _, fddt in
            rowsB.withLock { $0.append(contentsOf: fddt) }
        }

        // Now take A's blocked lookup finishes after cancellation!
        let continuation = resumeOldMark.withLock { waiting in
            let one = waiting
            waiting = nil
            return one
        }
        try XCTUnwrap(continuation).resume(returning: [Float](repeating: 0.9, count: 50 * 4))
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(rowsB.withLock { $0.isEmpty }, "cancelled old lookup must not deliver marks to take B")
        XCTAssertTrue(rowsA.withLock { $0.isEmpty }, "cancelled old lookup must not forward marks after cancel")
        threeMic.unregisterLiveMarkConsumer(for: sessionB)
    }

    /// Even when `stopLiveChecks()` (not `cancel()`) ends live checks on take A
    /// while a non-cancellable live diarizer is already in flight, take A's late
    /// marks must neither fire after stop nor steer take B.
    func testStopLiveChecksBlocksPendingLiveLookFromSteeringNextTake() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        let provider = OreThreeMicProvider(isEnabled: { true })
        state.threeMicProvider = provider
        let held = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let leaked = Counter()
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "owner", audioDuration: 4, processingDuration: 0.01)
        }
        state.cleanerMarksOfSound = { _, _ in
            await withCheckedContinuation { c in held.withLock { $0 = c } }
            return Self.marks(voiced: 50, other: 23)
        }
        let sessionA = DictationSessionID()
        let sessionB = DictationSessionID()
        provider.registerLiveMarkConsumer(for: sessionA) { _, _ in }
        let source = try XCTUnwrap(state.voiceCleanerSource())
        var current = source.startTake(session: sessionA)
        let wasReleased = { [weak current] in current == nil }
        XCTAssertNotNil(current)
        current?.hear(Self.makeTone(seconds: 4))
        try await waitUntil { held.withLock { $0 != nil } }
        provider.unregisterLiveMarkConsumer(for: sessionA)
        current?.stopLiveChecks()
        current = nil
        provider.registerLiveMarkConsumer(for: sessionB) { _, _ in _ = leaked.increment() }
        let completion = held.withLock { c in
            defer { c = nil }
            return c
        }
        try XCTUnwrap(completion).resume()
        try await waitUntil { wasReleased() }
        XCTAssertEqual(leaked.value, 0)
        provider.unregisterLiveMarkConsumer(for: sessionB)
    }

    /// Another take's sound never meets what was cleaned of this one.
    func testATakeFinishedWithAnotherSoundIsCleanedFromItsStart() async throws {
        let (begun, fed) = try await finish((0..<48_000).map { Float(sin(Double($0) * 0.9)) * 0.3 })
        XCTAssertEqual(begun, 2)
        XCTAssertEqual(fed, 48_000)
    }

    /// Hears 1.5 s of a tone and ends with `finished`. How many takes the cleaner began, and what the last one was given.
    private func finish(_ finished: [Float]) async throws -> (begun: Int, fed: Int?) {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.65) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned owner words", audioDuration: 3, processingDuration: 0.01, usedSpeakerConditioning: true)
        }
        await harness.capture.setBufferedSamples(finished)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        await harness.capture.emitLiveAudio(Array(Self.makeTone(seconds: 3)[0..<24_000]))
        try await waitUntil { cleaner.begunTakes.count == 1 }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Cleaned owner words"])
        return (cleaner.begunTakes.count, cleaner.begunTakes.last?.totalFedAtFinish)
    }

    func testLowerCleanedLikenessKeepsPlainText() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.30) : Float(0.50) } ?? 0.50
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "worse cleaned", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
        }

        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Plain text")
    }

    func testWholeTakeShareUnderPointTwoSkipsFinishAndKeepsPlainText() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 20, other: 3) } // 0.15 < 0.20
        state.cleanerLikenessOfSound = { _, _ in 0.6 }
        state.cleanerReadSound = { _, _, _ in
            XCTFail("Voice 5.1 must not re-read when share is under 0.20")
            return ASRResult(text: "", audioDuration: 2, processingDuration: 0)
        }

        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Plain text")
        XCTAssertEqual(cleaner.begunTakes.count, 0)
    }

    // MARK: - Point 4: Failure or > 1.5 s timeout falls back to plain text

    func testCleanerFailureNeverLosesDictation() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.failFinish = true
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.6 }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned", audioDuration: 2, processingDuration: 0.01)
        }

        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Plain text")
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    func testCleanerTimeoutAfter1500msTypesPlainText() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.finishDelay = .seconds(5)
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.6 }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "too slow", audioDuration: 2, processingDuration: 0.01)
        }

        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Plain text")
        XCTAssertEqual(cleaner.begunTakes.count, 1)
        XCTAssertTrue(cleaner.begunTakes.allSatisfy { $0.wasCancelled })
    }

    // MARK: - Point 5 & 6: SecondEar gets cleaned iff used; History keeps plain WAV only

    func testKeptRecordingStaysPlainAndCleanedSoundNeverTouchesDisk() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.70) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned owner words", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
        }

        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Cleaned owner words")

        // Kept History recording is the plain WAV (never the cleaned float buffer),
        // and no cleaned audio file exists anywhere under harness.root.
        let entry = try XCTUnwrap(state.history.first)
        let savedURL = try XCTUnwrap(state.historyAudioURL(for: entry))
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedURL.path))
        let allFiles = FileManager.default.enumerator(at: harness.root, includingPropertiesForKeys: nil)?
            .compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        XCTAssertFalse(allFiles.contains(where: { $0.contains("clean") && $0.hasSuffix(".wav") }))
    }

    func testSecondEarHearsCleanedIffUsed() async throws {
        try skipOnIntel()
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        let ear = RecordingSecondEar()
        try putSecondEarMarker()
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, file in ear.file = file; return ear }
        await state.refreshModelState()

        let words = [
            ASRResult.Word(text: "мы", start: 0, end: 0.2, confidence: 0.99),
            ASRResult.Word(text: "идем", start: 0.2, end: 0.5, confidence: 0.99),
            ASRResult.Word(text: "в", start: 0.5, end: 0.6, confidence: 0.99),
            ASRResult.Word(text: "магозин", start: 0.6, end: 1.0, confidence: 0.4),
        ]
        harness.transcription.text = "мы идем в магозин"
        harness.transcription.words = words
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.70) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(
                text: "мы идем в магозин",
                words: words,
                audioDuration: 2,
                processingDuration: 0.01,
                usedSpeakerConditioning: true
            )
        }

        let plain = Self.makeTone(seconds: 2)
        _ = try await dictate(state, audio: plain)

        // SecondEar heard what Voice 5.1 read, the half cleaned take and NOT the plain one.
        let half = try XCTUnwrap(HalfCleaned.mix(plain, with: [Float](repeating: 0.77, count: plain.count)))
        XCTAssertEqual(ear.heardSamples.last, LocalTranscriber.levelled(half))
        XCTAssertNotEqual(ear.heardSamples.last, plain)

        // Now reject cleaned (likeness drops): SecondEar must hear the PLAIN audio.
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.20) : Float(0.60) } ?? 0.60
        }
        _ = try await dictate(state, audio: plain)
        let heardPlain = try XCTUnwrap(ear.heardSamples.last)
        XCTAssertEqual(heardPlain, plain)
    }

    // MARK: - Concurrency edge cases from handover/prompt

    /// Key goes up while `begin()` + initial `hear(firstSeconds)` is still working.
    func testKeyUpWhileBeginStillWorksThroughFirstSecondsWaitsCleanlyWithNoDuplicateSamples() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.holdInitialHear = true
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.70) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned after wait", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
        }

        let audio = Self.makeTone(seconds: 2)
        await harness.capture.setBufferedSamples(audio)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        await harness.capture.emitLiveAudio(Array(audio[0..<16_000]))
        try await waitUntil { cleaner.begunTakes.count == 1 }

        // Release key while initial hear is still blocked!
        harness.monitor.onRelease?()
        try await Task.sleep(for: .milliseconds(40))
        cleaner.releaseInitialHear()
        try await waitUntil { state.dictationState == .idle }

        let take = try XCTUnwrap(cleaner.begunTakes.first)
        XCTAssertEqual(take.totalFedAtFinish, audio.count)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Cleaned after wait"])
    }

    /// Voice print / sample deleted while `owner(from:)` is running in background:
    /// deleted 192 numbers must never be resurrected.
    func testResetVoiceLockDuringOwnerLearningNeverResurrectsOwnerFile() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.holdOwner = true
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: false)
        let ownerFile = try AppPaths(root: harness.root).support()
            .appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)

        state.learnVoiceCleanerOwnerIfEnabled(from: Self.makeTone(seconds: 10))
        try await waitUntil { cleaner.ownerInFlight }

        // Delete voice print while owner computation is in flight.
        state.resetVoiceLockProfile()
        cleaner.releaseOwner()
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertFalse(FileManager.default.fileExists(atPath: ownerFile.path))
        XCTAssertNil(state.voiceCleanerOwnerStore?.load())
    }

    /// Removing extra models deletes `voice-cleaner-owner.json` just like Forget my voice.
    func testRemovingExtraModelsDeletesVoiceCleanerOwnerFile() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        let ownerFile = try AppPaths(root: harness.root).support()
            .appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownerFile.path))

        state.voicePack.removeInstalled()
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertFalse(FileManager.default.fileExists(atPath: ownerFile.path))
        XCTAssertNil(state.voiceCleanerOwnerStore?.load())
    }

    /// Voice print / sample deleted while a dictation is in progress:
    /// in-flight take abandons cleaning cleanly and never uses deleted owner.
    func testResetVoiceLockDuringActiveTakeAbandonsCleaning() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.holdFinish = true
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.70 }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "should not use deleted owner", audioDuration: 2, processingDuration: 0.01)
        }

        let audio = Self.makeTone(seconds: 2)
        await harness.capture.setBufferedSamples(audio)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { cleaner.finishInFlight }

        state.resetVoiceLockProfile()
        cleaner.releaseFinish()
        try await waitUntil { state.dictationState == .idle }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Plain text"])
    }

    /// A voice taught anew while a take is cleaned for the old one: the words
    /// cleaned for the old voice don't land.
    func testVoiceTaughtAnewDuringActiveTakeAbandonsCleaning() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.holdFinish = true
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        acceptEveryCleaning(state)

        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 2))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { cleaner.finishInFlight }

        // What a finished lesson does to the voice before it.
        state.clearVoiceCleanerOwner()
        cleaner.releaseFinish()
        try await waitUntil { state.dictationState == .idle }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Plain text"])
    }

    /// On by default, and without its file or its owner every take stays plain.
    func testOnByDefaultItLeavesATakeAloneWithoutItsFile() async throws {
        let state = try await enrolledState(enabled: false)
        harness.defaults.removeObject(forKey: AppState.cleansOtherVoicesKey)
        XCTAssertTrue(state.cleansOtherVoices)
        acceptEveryCleaning(state)
        state.locateVoiceCleanerFile = { _ in nil }
        let take = try XCTUnwrap(state.voiceCleanerSource()?.startTake())
        let audio = Self.makeTone(seconds: 2)
        take.hear(audio)
        let kept = await take.finish(
            plainSamples: audio, plainResult: ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        )
        XCTAssertNil(kept)
    }

    /// Turned off in the middle of a take, the cleaner gives up the sound it
    /// has, starts nothing more and changes no text.
    func testTurnedOffDuringATakeItStopsAtOnce() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        acceptEveryCleaning(state)
        let audio = Self.makeTone(seconds: 2)
        let plain = ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)

        // Before anything was cleaned.
        let waiting = try XCTUnwrap(state.voiceCleanerSource()?.startTake())
        harness.defaults.set(false, forKey: AppState.cleansOtherVoicesKey)
        waiting.hear(audio)
        let kept = await waiting.finish(plainSamples: audio, plainResult: plain)
        XCTAssertNil(kept)
        XCTAssertEqual(cleaner.begunTakes.count, 0)

        // While it cleans.
        harness.defaults.set(true, forKey: AppState.cleansOtherVoicesKey)
        let running = try XCTUnwrap(state.voiceCleanerSource()?.startTake())
        running.hear(audio)
        try await waitUntil { cleaner.begunTakes.count == 1 }
        harness.defaults.set(false, forKey: AppState.cleansOtherVoicesKey)
        running.hear(audio)
        XCTAssertEqual(cleaner.begunTakes.first?.wasCancelled, true)
        let after = await running.finish(plainSamples: audio + audio, plainResult: plain)
        XCTAssertNil(after)
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    /// Where the Lock could not be set for the second reading, the engine reads
    /// without it and says so. Those words may be a stranger's.
    func testCleanedReadingWithoutTheLockNeverCounts() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        acceptEveryCleaning(state)
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "words of a stranger", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: false)
        }
        let inserted = try await dictate(state, audio: Self.makeTone(seconds: 2))
        XCTAssertEqual(inserted, "Plain text")
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    /// The numbers serve the microphone of the lesson and no other, whether that
    /// one has a voice of its own (earlier versions kept one for each) or not.
    func testOwnerServesOnlyTheMicrophoneOfTheLesson() async throws {
        let activeDevice = OSAllocatedUnfairLock(initialState: "TestMic")
        harness.activeInputDeviceUIDOverride = { _ in activeDevice.withLock { $0 } }
        for hasItsOwnVoice in [false, true] {
            activeDevice.withLock { $0 = "TestMic" }
            let cleaner = try ScriptedCleaner(file: cleanerURL())
            let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true, otherMicrophone: hasItsOwnVoice ? "Other" : nil)
            acceptEveryCleaning(state)
            let first = try await dictate(state, audio: Self.makeTone(seconds: 2))
            XCTAssertEqual(first, "Cleaned words")

            activeDevice.withLock { $0 = "Other" }
            let second = try await dictate(state, audio: Self.makeTone(seconds: 2))
            XCTAssertEqual(second, "Plain text")
            XCTAssertEqual(cleaner.begunTakes.count, 1)
        }
    }

    /// The helper may take up to 1.65 s after the key here. The 1.3 s that a cleaner
    /// would leave it do not count where no cleaner can run.
    func testMissingCleanerOwnerLeavesTimeForThePlainHelper() async throws {
        let state = try await enrolledState(enabled: true, preSaveOwner: false)
        acceptEveryCleaning(state)
        let controller = try XCTUnwrap(state.controller)
        harness.transcription.delay = .milliseconds(700)
        harness.transcription.text = "мы идем в магазин"
        controller.secondEar = {
            SecondEarSource(taught: [], readers: [.russian: { _, _ in
                try? await Task.sleep(for: .milliseconds(650))
                return "мы идем в магазин"
            }])
        }
        var answered = false
        controller.onSecondEar = { answered = $0.answered }
        _ = try await dictate(state, audio: Self.makeTone(seconds: 10))
        XCTAssertTrue(answered)
    }

    /// The microphone opens at the key-down, whatever the disk is doing, and a
    /// disk that is slow after the release costs no more than the 1.5 s either.
    func testSlowFileHoldsUpNeitherTheKeyNorTheWords() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        acceptEveryCleaning(state)
        let file = cleaner.file
        state.locateVoiceCleanerFile = { _ in
            Thread.sleep(forTimeInterval: 2.5)
            return file
        }
        state.voiceCleaners = nil

        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 2))
        let pressed = ContinuousClock.now
        harness.monitor.onPress?()
        XCTAssertLessThan(pressed.duration(to: .now), .seconds(1), "the press waits for no file")
        try await waitUntil { state.dictationState == .listening }
        let released = ContinuousClock.now
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertLessThanOrEqual(released.duration(to: .now), VoiceCleanerSource.postKeyUpLimit)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Plain text"])
    }

    /// Looking for a stranger keeps the speaker engine busy, and a look cannot be
    /// stopped in the middle. The plain words need Voice Lock's engine at once
    /// when the key goes up, so the two may not be one.
    func testCleanerDoesNotShareVoiceLocksSpeakerEngine() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerReadSound = { _, _, _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) }
        let take = try XCTUnwrap(state.voiceCleanerSource()?.startTake())
        let isHeld = OSAllocatedUnfairLock(initialState: false)
        let busy = Task.detached { [speaker = state.speakerDiarizer] in
            await speaker.hold(for: 2) { isHeld.withLock { $0 = true } }
        }
        try await waitUntil { isHeld.withLock { $0 } }
        let asked = ContinuousClock.now
        _ = await take.finish(
            plainSamples: Self.makeTone(seconds: 2),
            plainResult: ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        )
        XCTAssertLessThan(asked.duration(to: .now), .seconds(1))
        await busy.value
    }

    /// After a rest the engine is loaded again while the person speaks, and
    /// says only then that it can listen for one voice. That take is cleaned as
    /// well. For an engine that never can, nothing is looked for.
    func testTakeThatBeginsWhileTheEngineIsLoadedIsCleanedToo() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        acceptEveryCleaning(state)
        state.cleanerReadSound = nil
        let looks = Counter()
        let file = cleaner.file
        state.locateVoiceCleanerFile = { _ in
            looks.increment()
            return file
        }
        state.voiceCleaners = nil
        let audio = Self.makeTone(seconds: 2)
        let plain = ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        let engine = LoadingRecognizer()
        state.transcriber = engine

        if let never = state.voiceCleanerSource()?.startTake() {
            never.hear(audio)
            let kept = await never.finish(plainSamples: audio, plainResult: plain)
            XCTAssertNil(kept)
        }
        XCTAssertEqual(looks.value, 0)

        let cold = try XCTUnwrap(state.voiceCleanerSource()?.startTake(), "an engine that loads must not cost the take its cleaner")
        cold.hear(Array(audio.prefix(16_000)))
        engine.isLoaded = true
        cold.hear(Array(audio.suffix(16_000)))
        let cleaned = await cold.finish(plainSamples: audio, plainResult: plain)
        XCTAssertEqual(cleaned?.result.text, "words of the owner")
        XCTAssertEqual(looks.value, 1)
    }

    /// Takes longer than 120 s (including 10-minute takes) stop live checks,
    /// cancel any running cleaner take, free buffered audio, and skip finish.
    func testTakesOver120SecondsStopBufferingAndCancelCleanerCleanly() async throws {
        XCTAssertEqual(VoiceCleanerSession.defaultMaxTrackedSamples, 120 * 16_000)

        // 1. Live-triggered take crossing the cap immediately cancels its cleaner take.
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let markCalls = Counter()
        let owner = [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)
        let session = VoiceCleanerSession(
            lookUp: { (cleaner, owner) },
            isOwnerStillValid: { true },
            hearVoice: { _ in
                markCalls.increment()
                return SpeakerConditioning(ownerEmbedding: Self.ownerVoiceprint, fddt: Self.marks(voiced: 15, other: 4))
            },
            scanLikeness: { _, _ in 0.65 },
            readCleaned: { _, _, _ in
                XCTFail("readCleaned must not run past maxTrackedSamples")
                return ASRResult(text: "never", audioDuration: 1, processingDuration: 0)
            },
            maxTrackedSamples: 32_000
        )

        let oneSecond = [Float](repeating: 0.1, count: 16_000)
        session.hear(oneSecond)
        try await waitUntil { cleaner.begunTakes.count == 1 }
        let liveTake = try XCTUnwrap(cleaner.begunTakes.first)
        XCTAssertFalse(liveTake.wasCancelled)

        // Crossing 32,000 samples (total 48,000) abandons live tracking and cancels liveTake.
        session.hear(oneSecond)
        session.hear(oneSecond)
        XCTAssertTrue(liveTake.wasCancelled, "crossing maxTrackedSamples must cancel active cleaner take")

        let callsAtCap = markCalls.value
        let oversized = [Float](repeating: 0.1, count: 48_000)
        let result = await session.finish(
            plainSamples: oversized,
            plainResult: ASRResult(text: "long take", audioDuration: 3, processingDuration: 0.01)
        )
        XCTAssertNil(result)
        XCTAssertEqual(markCalls.value, callsAtCap, "finish past maxTrackedSamples must not re-run marks")

        // 2. Real 120 s ceiling fed 10 minutes of 1 s chunks stays bounded and quiet after 120 s.
        let tenMinCalls = Counter()
        let tenMinSession = VoiceCleanerSession(
            lookUp: { (cleaner, owner) },
            isOwnerStillValid: { true },
            hearVoice: { samples in
                guard !Task.isCancelled else { return nil }
                tenMinCalls.increment()
                XCTAssertLessThanOrEqual(samples.count, VoiceCleanerSession.defaultMaxTrackedSamples)
                return SpeakerConditioning(ownerEmbedding: Self.ownerVoiceprint, fddt: Self.marks(voiced: 12, other: 0))
            },
            scanLikeness: { _, _ in 0.6 },
            readCleaned: { _, _, _ in ASRResult(text: "", audioDuration: 1, processingDuration: 0) }
        )
        for _ in 0..<121 { tenMinSession.hear(oneSecond) }
        try await Task.sleep(for: .milliseconds(30))
        let countAfter121s = tenMinCalls.value
        for _ in 121..<600 { tenMinSession.hear(oneSecond) }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(tenMinCalls.value, countAfter121s, "no mark checks may run past 120 s during a 10-minute take")
        tenMinSession.cancel()
    }

    /// What is left to clean begins with the key-up, beside the plain
    /// recognition, and each sound is looked at once.
    func testTheRestIsCleanedBesideThePlainRecognition() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let looks = Counter(), takeLooks = Counter()
        let session = Self.session(cleaner, takeLooks: takeLooks, looks: looks)
        let audio = Self.makeTone(seconds: 2)
        session.hear(audio)
        try await waitUntil { cleaner.begunTakes.count == 1 }
        let liveLooks = looks.value

        session.takeIsOver(audio, isReadWhole: true)
        try await waitUntil { cleaner.begunTakes[0].totalFedAtFinish == 32_000 }
        let plain = ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        let reading = await session.finish(plainSamples: audio, plainResult: plain)
        XCTAssertEqual(reading?.result.text, "cleaned")
        XCTAssertEqual(takeLooks.value, 1)
        XCTAssertEqual(looks.value, liveLooks + 2, "the cleaned sound and the half cleaned one")
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    /// While the key is held the look after it is prepared, before the cleaner
    /// began and after it, and at the end the sound is forgotten.
    func testTheLookAfterTheKeyIsPrepared() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let followed = OSAllocatedUnfairLock(initialState: [Int?]())
        let session = Self.session(cleaner, follow: { samples in followed.withLock { $0.append(samples?.count) } })
        let audio = Self.makeTone(seconds: 1)
        session.hear(audio)
        try await waitUntil { cleaner.begunTakes.count == 1 }
        session.hear(audio)
        try await waitUntil { followed.withLock { $0.count } == 2 }
        XCTAssertEqual(followed.withLock { $0 }, [16_000, 32_000])
        _ = await session.finish(
            plainSamples: audio + audio, plainResult: ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        )
        try await waitUntil { followed.withLock { $0.count } == 3 }
        XCTAssertEqual(followed.withLock { $0.last }, .some(nil))
    }

    /// The voices of the whole take say that nobody else spoke: the cleaner is
    /// told to stop, and nobody waits for it.
    func testNobodyWaitsForTheCleanerWhereOnePersonSpeaks() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.holdFinish = true
        let session = Self.session(cleaner, ofTheTake: Self.marks(voiced: 20, other: 3))
        let audio = Self.makeTone(seconds: 2)
        session.hear(audio)
        try await waitUntil { cleaner.begunTakes.count == 1 }
        session.takeIsOver(audio, isReadWhole: true)
        let asked = ContinuousClock.now
        let reading = await session.finish(
            plainSamples: audio, plainResult: ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        )
        XCTAssertNil(reading)
        XCTAssertLessThan(asked.duration(to: .now), .seconds(1))
        XCTAssertTrue(cleaner.begunTakes[0].wasCancelled)
        XCTAssertFalse(session.touchedRecognizer)
        cleaner.releaseFinish()
    }

    /// A cleaned sound that is less like the person is refused before anybody
    /// reads it.
    func testACleaningThatFailedIsNotRead() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let session = Self.session(cleaner, likeness: { $0.first.map { abs($0 - 0.77) < 0.01 } == true ? 0.3 : 0.5 })
        let audio = Self.makeTone(seconds: 2)
        session.takeIsOver(audio, isReadWhole: true)
        let reading = await session.finish(
            plainSamples: audio, plainResult: ASRResult(text: "plain", audioDuration: 2, processingDuration: 0)
        )
        XCTAssertNil(reading)
        XCTAssertEqual(cleaner.begunTakes.count, 1)
        XCTAssertFalse(session.touchedRecognizer)
    }

    /// Before the key nobody else was heard, so nothing is cleaned yet when it is
    /// asked whose words these are.
    func testWhoseWordsTheseAreIsAskedOfATakeNobodyHasCleanedYet() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let session = Self.session(cleaner, likeness: { $0.first.map { abs($0 - 0.77) < 0.01 } == true ? 0.2 : 0.1 })
        let likeness = await session.likeness(of: Self.makeTone(seconds: 3))
        XCTAssertEqual(likeness, 0.2)
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    func testTheCleanerCanFinishBeforeTheQuestionStarts() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let session = Self.session(cleaner, likeness: { $0.first == 0.77 ? 0.2 : 0.1 })
        let audio = Self.makeTone(seconds: 3)
        _ = await session.finish(
            plainSamples: audio, plainResult: ASRResult(text: "plain", audioDuration: 3, processingDuration: 0)
        )
        session.cancel()
        let likeness = await session.likeness(of: audio)
        XCTAssertEqual(likeness, 0.2)
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    /// The part that Voice Lock allows is cleaned by itself, and its likeness is its
    /// own. The same sound asked for again is not cleaned again.
    func testWhatIsLeftAfterARefusalIsCleanedByItself() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL()), looks = Counter()
        let session = Self.session(cleaner, takeLooks: looks, likeness: { Float($0.count) / 1_000_000 })
        let take = Self.makeTone(seconds: 3), allowed = Array(take[0..<32_000])
        let plain = ASRResult(text: "plain", audioDuration: 3, processingDuration: 0)
        session.takeIsOver(take, isReadWhole: true)
        _ = await session.finish(plainSamples: take, plainResult: plain)
        _ = await session.mix(take)
        XCTAssertEqual(cleaner.begunTakes.map(\.totalFedAtFinish), [48_000], "an ordinary take is cleaned once")
        XCTAssertEqual(looks.value, 1)
        _ = await session.finish(plainSamples: allowed, plainResult: plain)
        let likeness = await session.likeness(of: allowed)
        XCTAssertEqual(likeness, 0.032)
        XCTAssertEqual(cleaner.begunTakes.map(\.totalFedAtFinish), [48_000, 32_000])
        XCTAssertEqual(looks.value, 2)
    }

    /// Cleaning may change the apparent style. Only the original chooses the hold comparison.
    func testCleanedWhisperSelectionCannotClearSpokenHold() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let checks = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let session = VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearTake: { _, _ in
                SpeakerConditioning(ownerEmbedding: Self.ownerVoiceprint, fddt: Self.marks(voiced: 15, other: 4))
            },
            hearVoice: { _ in
                var result = SpeakerConditioning(ownerEmbedding: Self.ownerVoiceprint, fddt: Self.marks(voiced: 15, other: 4))
                result?.usedWhisperedMark = true
                return result
            },
            scanLikeness: { _, _ in 0.8 },
            scanSpokenLikeness: { _, reading in
                checks.withLock { $0.append(reading.usedWhisperedMark) }
                return reading.usedWhisperedMark ? 0.2 : 0.1
            },
            readCleaned: { _, _, _ in throw CancellationError() }
        )
        defer { session.cancel() }
        let score = await session.likeness(of: Self.makeTone(seconds: 3))
        XCTAssertEqual(score, 0.2)
        XCTAssertEqual(checks.withLock { $0 }, [false, true])
    }

    func testAnInvalidScoreCannotCountAgainstTheOwner() async throws {
        for (plain, cleaned) in [(Float(0.1), Float.nan), (-Float.infinity, Float(0.1))] {
            let cleaner = try ScriptedCleaner(file: cleanerURL())
            let session = Self.session(cleaner, likeness: { $0.first == 0.77 ? cleaned : plain })
            let likeness = await session.likeness(of: Self.makeTone(seconds: 3))
            XCTAssertNil(likeness)
        }
    }

    func testWhisperComparisonNeverStartsCleaningOrBorrowsChangedSamples() async throws {
        let x = Self.makeTone(seconds: 2)
        var changed = x
        changed[100] += 0.01
        for optedIn in [false, true] {
            let backing = try ScriptedCleaner(file: cleanerURL())
            let session = Self.session(backing, keepExactWhisper: optedIn)
            let take: any VoiceCleanerTakeRunning = session
            let early = await take.exactWhisperMix(x)
            XCTAssertNil(early)
            XCTAssertTrue(backing.begunTakes.isEmpty)
            take.takeIsOver(x, isReadWhole: true)
            _ = await take.mix(x)
            let exact = await take.exactWhisperMix(x)
            let other = await take.exactWhisperMix(changed)
            XCTAssertNil(other, "Equal lengths do not prove an identical source")
            let cleaned = [Float](repeating: 0.77, count: x.count)
            XCTAssertEqual(exact, optedIn ? HalfCleaned.mix(x, with: cleaned) : nil)
            XCTAssertEqual(backing.begunTakes.count, 1)
            take.cancel()
            let late = await take.exactWhisperMix(x)
            XCTAssertNil(late)
        }
    }

    func testMouthRecheckRequiresExactSpokenMixFromThisFinishedTake() async throws {
        let x = Self.makeTone(seconds: 2)
        var changed = x
        changed[100] += 0.01
        for enabled in [false, true] {
            let backing = try ScriptedCleaner(file: cleanerURL())
            let take: any VoiceCleanerTakeRunning = Self.session(backing, keepExactWhisper: enabled)
            let early = await take.spokenMix(x, used: x)
            XCTAssertNil(early)
            XCTAssertTrue(backing.begunTakes.isEmpty)
            take.takeIsOver(x, isReadWhole: true)
            let used = await take.mix(x)
            let mixed = try XCTUnwrap(used)
            let answer = await take.spokenMix(x, used: mixed)
            XCTAssertEqual(answer != nil, enabled)
            let fromAnotherTake = await take.spokenMix(changed, used: mixed)
            XCTAssertNil(fromAnotherTake)
            var substitute = mixed
            substitute[100] += 0.01
            let notRead = await take.spokenMix(x, used: substitute)
            XCTAssertNil(notRead)
            XCTAssertEqual(backing.begunTakes.count, 1)
            take.cancel()
            let late = await take.spokenMix(x, used: mixed)
            XCTAssertNil(late)
        }
    }

    func testJoinedMicrophonesMayKeepOrdinaryMixButCannotProveWhisperSeparation() async throws {
        let backing = try ScriptedCleaner(file: cleanerURL())
        let session = Self.session(backing, keepExactWhisper: true)
        let recorded = Self.makeTone(seconds: 2)
        session.hear(Array(recorded.prefix(16_000)))
        try await waitUntil { backing.begunTakes.first?.heardCount == 16_000 }
        let joined = recorded.map { $0 * 0.9 }
        XCTAssertTrue(VoiceCleanerSession.isSameTake(Array(recorded.prefix(16_000)), joined))
        session.takeIsOver(joined, isReadWhole: true)
        let ordinary = await session.mix(joined)
        let separated = await session.exactWhisperMix(joined)
        XCTAssertNotNil(ordinary)
        XCTAssertNil(separated)
        XCTAssertEqual(backing.begunTakes.count, 1)
        session.cancel()
    }

    private static func session(
        _ cleaner: ScriptedCleaner, takeLooks: Counter = Counter(), looks: Counter = Counter(),
        keepExactWhisper: Bool = false,
        ofTheTake: [Float] = marks(voiced: 15, other: 4),
        follow: @escaping @Sendable ([Float]?) -> Void = { _ in },
        likeness: @escaping @Sendable ([Float]) -> Float = { _ in 0.6 }
    ) -> VoiceCleanerSession {
        VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearTake: { _, _ in
                takeLooks.increment()
                return SpeakerConditioning(ownerEmbedding: ownerVoiceprint, fddt: ofTheTake)
            },
            hearVoice: { _ in
                looks.increment()
                return SpeakerConditioning(ownerEmbedding: ownerVoiceprint, fddt: marks(voiced: 15, other: 4))
            },
            keepExactWhisper: keepExactWhisper,
            followVoice: { samples, _ in follow(samples) },
            scanLikeness: { samples, _ in likeness(samples) },
            readCleaned: { _, _, _ in
                ASRResult(text: "cleaned", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            }
        )
    }

    /// Mid-take device switch and mid-take microphone disconnect both keep the
    /// cleaner leak-free and safe across back-to-back takes.
    func testMidTakeDeviceSwitchAndDisconnectHandleCleanerCleanly() async throws {
        let activeDevice = OSAllocatedUnfairLock(initialState: "TestMic")
        harness.activeInputDeviceUIDOverride = { _ in activeDevice.withLock { $0 } }

        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner, preSaveOwner: true)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 ? Float(0.70) : Float(0.40) } ?? 0.40
        }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned across switch", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
        }

        // 1. Default input device switches mid-take (no disconnect): take completes cleanly.
        let audio = Self.makeTone(seconds: 2)
        await harness.capture.setBufferedSamples(audio)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        await harness.capture.emitLiveAudio(Array(audio[0..<16_000]))
        try await waitUntil { cleaner.begunTakes.count == 1 }

        activeDevice.withLock { $0 = "BluetoothHeadset" }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.last, "Cleaned across switch")

        // 2. Mid-take microphone disconnect cancels the active cleaner take cleanly.
        activeDevice.withLock { $0 = "TestMic" }
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        await harness.capture.emitLiveAudio(Array(audio[0..<16_000]))
        try await waitUntil { cleaner.begunTakes.count == 2 }
        let disconnectedTake = try XCTUnwrap(cleaner.begunTakes.last)
        let running = await harness.capture.session
        let session = try XCTUnwrap(running)
        harness.captureFailure?(session, .deviceDisconnected)
        try await waitUntil { state.dictationState == .idle }
        XCTAssertTrue(disconnectedTake.wasCancelled, "mid-take device disconnect must cancel active cleaner take")
    }

    func testLogLineContainsNumbersOnly() {
        let report = VoiceCleanerReport(
            audio: .seconds(4.5), waited: .milliseconds(320), usedCleaned: true, timedOut: false
        )
        XCTAssertEqual(
            AppState.voiceCleanerLine(report),
            "voice cleaner audio=4.50s waited=0.32s used=yes timeout=no"
        )
    }

    // MARK: - The cleaner on the 0.70 dictation path

    func testLateRecheckWhileCleaningUsesOnlyTheCurrentSecondEar() async throws {
        try skipOnIntel()
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        acceptEveryCleaning(state)
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "мы идем в магазин утром", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
        }
        let ear = ScriptedSecondEar()
        ear.holdPreparation = true
        try putSecondEarMarker()
        state.secondEars.memory = 16 << 30
        state.secondEars.makeEar = { _, file in ear.file = file; return ear }
        await state.secondEars.refresh()
        let rejectOld = try XCTUnwrap(ear.finishPreparation)
        let old = try XCTUnwrap(state.secondEars.readers[.russian])
        state.checksWordsTwice = false
        await state.secondEars.refresh()
        ear.holdPreparation = false

        cleaner.holdFinish = true
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 2))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { cleaner.finishInFlight }
        state.checksWordsTwice = true
        rejectOld(false)
        try await waitUntil { ear.preparations == 2 }
        let stale = await old([0], "")
        XCTAssertNil(stale)
        cleaner.releaseFinish()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(ear.readings, 1)
        XCTAssertTrue(state.secondEars.state(of: .russian).isReady)
        XCTAssertEqual(state.lastTakeText, "Мы идём в магазин утром")
    }

    func testWaitingCleanedWordsPasteWithoutOpeningTheMicrophoneAgain() async throws {
        harness.waitingTapLimit = .seconds(30)
        harness.copyFailure = TextInsertionError.clipboardWriteFailed
        harness.inserter.frontmost = TargetApplication(bundleIdentifier: "test.notes", processIdentifier: 2, localizedName: "Notes")
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        acceptEveryCleaning(state)
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 2))
        await harness.inserter.setError(.pasteNotRead)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Cleaned words")
        XCTAssertNil(state.controller?.pendingRecovery)
        XCTAssertEqual(state.controller?.lastTakeWords.count, 0)

        harness.copyFailure = nil
        await harness.inserter.setError(nil)
        harness.monitor.onPress?()
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle && state.waitingWords == nil }
        let starts = await harness.capture.startCount
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(pasted, ["Cleaned words"])
        XCTAssertEqual(state.history.map(\.text), ["Cleaned words"])
    }

    func testDeleteAllDuringCleanedPasteForgetsThatTakeOnly() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        acceptEveryCleaning(state)
        let audio = Self.makeTone(seconds: 2)
        await harness.capture.setBufferedSamples(audio)
        await harness.inserter.holdInsertions()
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .inserting }
        state.clearHistory()
        await harness.inserter.releaseInsertions()
        try await waitUntil { state.dictationState == .idle }
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Cleaned words"])
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.lastTakeText)
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(state.controller?.lastTakeWords.count, 0)
        _ = try await dictate(state, audio: audio)
        XCTAssertEqual(state.history.map(\.text), ["Cleaned words"])
    }

    func testReleaseDuringRecoveryKeepsItsOriginalCleanerDeadline() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        acceptEveryCleaning(state)
        _ = try await dictate(state, audio: Self.makeTone(seconds: 2))
        await harness.inserter.holdInsertions()
        state.pasteLastTake()
        try await waitUntil { state.dictationState == .inserting }
        harness.monitor.onPress?()
        harness.monitor.releasedAt = .now - .seconds(2)
        harness.monitor.onRelease?()
        await harness.inserter.releaseInsertions()
        try await waitUntil { state.dictationState == .idle && state.lastTakeText == "Plain text" }
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Cleaned words", "Cleaned words", "Plain text"])
        XCTAssertEqual(cleaner.begunTakes.count, 1)
    }

    func testCleanerWaitDoesNotKeepVolumeDownOrShowUncheckedWords() async throws {
        let speakers = TestSpeakers()
        harness.soundVolumeDriver = speakers
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        acceptEveryCleaning(state)
        state.autoPauseMedia = false
        state.quieterSound = true
        state.showsLivePreview = true
        cleaner.holdFinish = true
        await harness.capture.holdWake()
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 2))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        XCTAssertEqual(state.livePreviewCover, .voiceLock)
        XCTAssertEqual(speakers.checks, 0)
        await harness.capture.releaseWake()
        try await waitUntil { speakers.current < 0.8 }
        harness.monitor.onRelease?()
        try await waitUntil { cleaner.finishInFlight && speakers.current == 0.8 }
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertNotEqual(state.menuBarState, .listening)
        cleaner.releaseFinish()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(state.lastTakeText, "Cleaned words")
    }

    // MARK: - Helpers

    private nonisolated static let ownerVoiceprint: [Float] = {
        var v = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        v[0] = 1
        return v
    }()

    private func putDictationsInHistory() throws {
        let folder = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sound = MadeUpVoice.wav([Self.makeVoiceHum(seconds: 6)])
        let entries = try (0..<4).map { index in
            let name = "owner-\(index).wav"
            try sound.write(to: folder.appending(path: name))
            return HistoryEntry(
                date: Date(timeIntervalSinceNow: -Double(index) * 60),
                text: "Owner take",
                audioFileName: name,
                durationSeconds: 6
            )
        }
        try JSONEncoder().encode(entries).write(to: folder.appending(path: "history.json"))
    }

    private func cleanerURL() throws -> URL {
        let models = try AppPaths(root: harness.root).models()
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let url = models.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try Data("stub".utf8).write(to: url)
        return url
    }

    /// A stranger in every take, and a cleaned reading that wins.
    private func acceptEveryCleaning(_ state: AppState) {
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.70 }
        state.cleanerReadSound = { _, _, _ in
            ASRResult(text: "cleaned words", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
        }
    }

    private func enrolledState(
        enabled: Bool,
        cleaner: ScriptedCleaner? = nil,
        preSaveOwner: Bool = true,
        otherMicrophone: String? = nil
    ) async throws -> AppState {
        harness.defaults.set(enabled, forKey: AppState.cleansOtherVoicesKey)
        harness.defaults.set(true, forKey: "voiceLockEnabled")
        harness.transcription.text = "plain text"
        // The plain reading already passed Voice Lock in the recognizer.
        // The diarization marker has no weights for a second speaker check.
        harness.transcription.usedSpeakerConditioning = true

        let support = try AppPaths(root: harness.root).support()
        let profile = VoiceLockProfile(
            embedding: Self.ownerVoiceprint,
            enrolledSeconds: 15,
            sampleCount: 4,
            enrolledDeviceUID: "TestMic"
        )
        let profiles = VoiceLockProfileStore(
            fileURL: support.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        )
        try profiles.replaceAll(with: profile)
        if let otherMicrophone {
            try profiles.save(VoiceLockProfile(
                embedding: Self.ownerVoiceprint.reversed(), enrolledSeconds: 15, sampleCount: 4, enrolledDeviceUID: otherMicrophone
            ))
        }
        if preSaveOwner {
            let owner = try XCTUnwrap(VoiceCleanerOwner(
                embedding: [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension), of: profile
            ))
            try VoiceCleanerOwnerStore(
                fileURL: support.appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
            ).save(owner)
        }

        let state = harness.makeState()
        if let cleaner {
            state.locateVoiceCleanerFile = { _ in cleaner.file }
            state.makeVoiceCleaner = { _ in cleaner }
        }
        await state.refreshModelState()
        XCTAssertTrue(state.isVoiceLockActive)
        return state
    }

    private func dictate(_ state: AppState, audio: [Float]) async throws -> String? {
        await harness.capture.setBufferedSamples(audio)
        let before = await harness.inserter.insertedTexts.count
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, before + 1)
        return inserted.last
    }

    // MARK: - A take that doesn't sound like the person

    /// `cleaned` is asked only where the recorded take falls short and another voice was heard.
    private func takeThatMayBeSomebodyElses(
        isOn: Bool = true, recorded: Float, cleaned: Float, others: Int = 4, failsToClean: Bool = false
    ) async throws -> AppState {
        if isOn { harness.defaults.set(true, forKey: "otherVoiceWaits") }
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        cleaner.failFinish = failsToClean
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        harness.transcription.text = "see you all at the station on friday"
        state.controller?.secondEar = {
            SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        }
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: others) }
        state.cleanerLikenessOfSound = { samples, _ in
            samples.first.map { abs($0 - 0.77) < 0.01 } == true ? cleaned : recorded
        }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        return state
    }

    func testWordsOfAnotherVoiceWaitForAClick() async throws {
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        let words = "See you all at the station on friday"
        var typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)
        XCTAssertEqual(state.waitingWords?.words, words)
        XCTAssertEqual(state.waitingWords?.cause, .otherVoice)
        XCTAssertEqual(state.history.map(\.text), [words], "in History at once")
        XCTAssertTrue(harness.copied.isEmpty, "the clipboard is the person's")

        state.performWaitingAction()
        try await waitUntil { state.waitingWords == nil && state.dictationState == .idle }
        for _ in 0..<30_000 where await harness.inserter.insertedTexts.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [words])
        XCTAssertEqual(state.history.count, 1)
    }

    func testPasteLastCanOnlyShowTheHeldWordsAgain() async throws {
        harness.copiedDismissDelay = .milliseconds(150)
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        let held = try XCTUnwrap(state.waitingWords)
        harness.copyMonitor.onPress?()
        XCTAssertEqual(state.dictationState, .idle)
        try await waitUntil { state.waitingWords == nil }
        harness.copyMonitor.onPress?()
        XCTAssertEqual(state.waitingWords, held)
        state.keepWaitingWordsForLater()
        state.pasteLastTake()
        XCTAssertEqual(state.waitingWords, held)
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [])
        XCTAssertTrue(harness.copied.isEmpty)
    }

    func testFailedClicksStillNeedAClick() async throws {
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        let held = try XCTUnwrap(state.waitingWords)
        for error in [TextInsertionError.pasteNotRead, .clipboardRestoreFailed, .clipboardWriteFailed] {
            await harness.inserter.setError(error)
            state.performWaitingAction()
            XCTAssertEqual(state.dictationState, .inserting)
            try await waitUntil { state.dictationState == .idle }
            XCTAssertEqual(state.waitingWords, held)
            XCTAssertFalse(held.keyActs)
            harness.copyMonitor.onPress?()
            XCTAssertEqual(state.dictationState, .idle)
        }
        XCTAssertTrue(harness.copied.isEmpty)
        await harness.inserter.setError(nil)
        state.performWaitingAction()
        try await waitUntil { state.dictationState == .idle }
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [held.words])
    }

    func testUnsavedWordsWaitThroughAnOwnersTakeAndAFailedClick() async throws {
        harness.defaults.set(HistoryRetention.never.rawValue, forKey: "historyRetention")
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        let held = try XCTUnwrap(state.waitingWords)
        XCTAssertTrue(held.isUnsavedHold)
        XCTAssertEqual(state.heldMenuTake, held)
        XCTAssertFalse(held.leavesByItself)
        XCTAssertFalse(held.canKeepForLater)
        XCTAssertEqual(held.note, "These words aren’t saved. Paste or delete them before you quit Ramble.")
        harness.monitor.onEscape?()
        XCTAssertEqual(state.waitingWords, held)
        XCTAssertEqual(state.prepareForTermination(confirmStop: { true }) { _ in XCTFail() }, .terminateCancel)

        state.cleanerLikenessOfSound = { _, _ in 0.7 }
        harness.transcription.text = "Meet me at the green door"
        let own = try await dictate(state, audio: Self.makeTone(seconds: 3))
        let words = try XCTUnwrap(own)
        XCTAssertEqual(state.waitingWords, held)
        XCTAssertEqual(state.lastTakeText, words)
        XCTAssertEqual(state.menuTakes.first, words)
        XCTAssertNil(state.heldMenuTake)
        XCTAssertNil(state.menuTake, "The row is the owner's newest words, and the card has its own buttons.")
        harness.copyMonitor.onPress?()
        try await waitUntil { state.dictationState == .idle }
        await harness.inserter.setError(.clipboardWriteFailed)
        state.performWaitingAction()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords, held)
        await harness.inserter.setError(nil)
        state.performWaitingAction()
        try await waitUntil { state.dictationState == .idle }
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [words, words, held.words])
        XCTAssertTrue(harness.copied.isEmpty)
        XCTAssertEqual(state.lastTakeText, words)
        XCTAssertNil(state.waitingWords)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(harness.makeState().history.isEmpty)
    }

    func testEachUnsavedHoldHasItsOwnDelete() async throws {
        harness.defaults.set(HistoryRetention.never.rawValue, forKey: "historyRetention")
        let block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        let first = try XCTUnwrap(state.waitingWords)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let second = try XCTUnwrap(state.waitingWords)
        XCTAssertEqual(first.words, second.words)
        XCTAssertNotEqual(first, second)
        block.onWaitingDelete?(first)
        XCTAssertEqual(state.waitingWords, second)
        block.onWaitingDelete?(second)
        XCTAssertEqual(state.waitingWords, first)
        harness.copyMonitor.onPress?()
        XCTAssertEqual(state.dictationState, .idle)
        state.clearHistory()
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(harness.copied.isEmpty)
    }

    func testTheKeyOverWordsOfAnotherVoiceDictates() async throws {
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        XCTAssertNotNil(state.waitingWords)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        XCTAssertNil(state.waitingWords)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(state.history.count, 2)
        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty, "the second one is somebody else's, too")
    }

    func testAPersonWhoIsFoundInTheCleanedTakeIsTyped() async throws {
        for (recorded, cleaned, others, fails) in [
            (Float(0.1), Float(0.4), 4, false), (0.4, 0.1, 4, false), (0.4, 0.1, 0, false), (0.1, 0.1, 4, true),
        ] {
            let state = try await takeThatMayBeSomebodyElses(
                recorded: recorded, cleaned: cleaned, others: others, failsToClean: fails
            )
            XCTAssertNil(state.waitingWords, "\(recorded) \(cleaned) \(others) \(fails)")
        }
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed.count, 4)
    }

    func testOffByDefaultEveryTakeIsTyped() async throws {
        let state = try await takeThatMayBeSomebodyElses(isOn: false, recorded: 0.1, cleaned: 0.1)
        XCTAssertNil(state.waitingWords)
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed.count, 1)
    }

    func testWordsOfAnotherVoiceWaitWhenSpellingHelpersAreOff() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        state.checksWordsTwice = false
        XCTAssertNil(state.secondEarSource())
        harness.transcription.text = "Violet lanterns arrive at Copper Harbor"
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }

        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)
        XCTAssertEqual(state.waitingWords?.cause, .otherVoice)
        XCTAssertEqual(state.waitingWords?.words, "Violet lanterns arrive at Copper Harbor")
    }

    func testHeldEditInstructionRequiresClickToRewriteSelection() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        harness.permissions.accessibilityGranted = true
        harness.permissions.microphoneGranted = true
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        state.refreshPermissions()
        harness.focusedField.selected = "Copper Harbor opens on Tuesday"
        harness.intelligence.available = true
        harness.intelligence.rewrittenResult = "Blue."
        harness.transcription.text = "Replace the whole selection with blue"
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))

        harness.editSelectionMonitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.editSelectionMonitor.onPress?()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertNil(harness.intelligence.lastRewrite)
        var typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertEqual(state.waitingWords?.cause, .otherVoice)
        XCTAssertEqual(state.waitingWords?.action, .retry)
        XCTAssertEqual(state.waitingWords?.keyActs, false)
        XCTAssertEqual(state.waitingWords?.words, "Replace the whole selection with blue")

        state.performWaitingAction()
        try await waitUntil { !state.isRecoveryOperationActive && state.dictationState == .idle }
        XCTAssertEqual(harness.intelligence.lastRewrite?.text, "Copper Harbor opens on Tuesday")
        XCTAssertEqual(harness.intelligence.lastRewrite?.instruction, "Replace the whole selection with blue")
        typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, ["Blue."])
    }

    func testListenRequestGetsHeldOutcomeAndRefusedListenDoesNotStealLaterDictation() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        harness.permissions.accessibilityGranted = true
        harness.permissions.microphoneGranted = true
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        state.refreshPermissions()
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }

        let payloads = OSAllocatedUnfairLock<[String]>(initialState: [])
        let observer = harness.keyboardNotifications.addObserver(
            forName: Notification.Name(LocalNotice.listenCompleted),
            object: nil,
            queue: nil
        ) { note in
            if let value = note.object as? String {
                payloads.withLock { $0.append(value) }
            }
        }
        defer { harness.keyboardNotifications.removeObserver(observer) }

        // Way 1: accepted listen request ends in a hold -> correlated .held(entryID:), still in History.
        let req1 = UUID().uuidString
        harness.transcription.text = "Violet lanterns arrive at Copper Harbor"
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        harness.keyboardNotifications.post(name: Notification.Name(LocalNotice.listenRequest), object: req1)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await waitUntil { state.dictationState == .idle && state.waitingWords != nil }
        let heldEntry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(heldEntry.isOtherVoice, true)
        XCTAssertEqual(heldEntry.text, "Violet lanterns arrive at Copper Harbor")
        let req1Outcomes = payloads.withLock { $0 }.compactMap { LocalNotice.decodeListenOutcome($0, for: req1) }
        XCTAssertEqual(req1Outcomes, [.held(entryID: heldEntry.id)])

        // Way 2: listen requested while the held card is visible is refused immediately and gets nothing later.
        let req2 = UUID().uuidString
        harness.keyboardNotifications.post(name: Notification.Name(LocalNotice.listenRequest), object: req2)
        try await waitUntil {
            payloads.withLock { $0 }.compactMap { LocalNotice.decodeListenOutcome($0, for: req2) } == [.refused]
        }

        state.cleanerLikenessOfSound = { _, _ in 0.7 }
        harness.transcription.text = "Fold the emerald map for Tuesday"
        _ = try await dictate(state, audio: Self.makeTone(seconds: 3))
        let allReq2Outcomes = payloads.withLock { $0 }.compactMap { LocalNotice.decodeListenOutcome($0, for: req2) }
        XCTAssertEqual(allReq2Outcomes, [.refused], "refused listen must never receive a later dictation")
        let allReq1Outcomes = payloads.withLock { $0 }.compactMap { LocalNotice.decodeListenOutcome($0, for: req1) }
        XCTAssertEqual(allReq1Outcomes, [.held(entryID: heldEntry.id)], "settled listen must not receive a later dictation")
    }

    func testListenRequestWithOtherVoiceSwitchOffDeliversOwnTakeAtOnce() async throws {
        harness.defaults.set(false, forKey: "otherVoiceWaits")
        harness.permissions.accessibilityGranted = true
        harness.permissions.microphoneGranted = true
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        state.refreshPermissions()
        let likenessCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 0) }
        state.cleanerLikenessOfSound = { _, _ in
            likenessCalls.withLock { $0 += 1 }
            return 0.1
        }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }

        let payloads = OSAllocatedUnfairLock<[String]>(initialState: [])
        let observer = harness.keyboardNotifications.addObserver(
            forName: Notification.Name(LocalNotice.listenCompleted),
            object: nil,
            queue: nil
        ) { note in
            if let value = note.object as? String {
                payloads.withLock { $0.append(value) }
            }
        }
        defer { harness.keyboardNotifications.removeObserver(observer) }

        let req = UUID().uuidString
        harness.transcription.text = "Fold the emerald map for Tuesday"
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        harness.keyboardNotifications.post(name: Notification.Name(LocalNotice.listenRequest), object: req)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await waitUntil { state.dictationState == .idle }

        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, ["Fold the emerald map for Tuesday"])
        XCTAssertNil(state.waitingWords)
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, "Fold the emerald map for Tuesday")
        XCTAssertNil(entry.isOtherVoice)
        XCTAssertEqual(likenessCalls.withLock { $0 }, 0)
        let outcomes = payloads.withLock { $0 }.compactMap { LocalNotice.decodeListenOutcome($0, for: req) }
        XCTAssertEqual(outcomes, [.completed(entryID: entry.id)])

        // A later dictation must not trigger a second outcome for the settled listen request.
        harness.transcription.text = "Keep the copper key on the shelf"
        _ = try await dictate(state, audio: Self.makeTone(seconds: 3))
        let allOutcomes = payloads.withLock { $0 }.compactMap { LocalNotice.decodeListenOutcome($0, for: req) }
        XCTAssertEqual(allOutcomes, [.completed(entryID: entry.id)])
    }

    func testContinueDoesNotRewriteTheOwnersSavedTakeWithAHold() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        harness.permissions.accessibilityGranted = true
        harness.permissions.microphoneGranted = true
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        state.refreshPermissions()
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerLikenessOfSound = { _, _ in 0.7 }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }

        harness.transcription.text = "Fold the emerald map for Tuesday"
        _ = try await dictate(state, audio: Self.makeTone(seconds: 3))
        let original = try XCTUnwrap(state.history.first)
        state.setHistoryEntryKept(true, for: original)
        let starred = try XCTUnwrap(state.history.first { $0.id == original.id })
        let originalAudio = starred.audioFileName
        XCTAssertTrue(starred.isKept)

        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        harness.transcription.text = "Violet lanterns arrive at Copper Harbor"
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        state.beginContinueLastTake(entry: starred)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await waitUntil { state.dictationState == .idle && state.waitingWords != nil }

        XCTAssertEqual(state.history.count, 2, "held take must be saved separately, not appended")
        let preserved = try XCTUnwrap(state.history.first { $0.id == original.id })
        XCTAssertEqual(preserved.text, "Fold the emerald map for Tuesday")
        XCTAssertEqual(preserved.audioFileName, originalAudio)
        XCTAssertTrue(preserved.isKept)
        XCTAssertTrue(state.copyHistoryEntry(preserved))
        XCTAssertEqual(harness.copied.last, "Fold the emerald map for Tuesday")

        let held = try XCTUnwrap(state.history.first)
        XCTAssertNotEqual(held.id, original.id)
        XCTAssertEqual(held.text, "Violet lanterns arrive at Copper Harbor")
        XCTAssertEqual(held.isOtherVoice, true)
    }

    func testDeletingNewestUnsavedHoldKeepsMiddleOwnersTakeForCopyLast() async throws {
        harness.defaults.set(HistoryRetention.never.rawValue, forKey: "historyRetention")
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }

        // 1. Hold Violet (older than the owner's upcoming take).
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        harness.transcription.text = "Violet lanterns arrive at Copper Harbor"
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let violet = try XCTUnwrap(state.waitingWords)
        XCTAssertEqual(violet.words, "Violet lanterns arrive at Copper Harbor")

        // 2. Owner's Fold lands in the document.
        state.cleanerLikenessOfSound = { _, _ in 0.7 }
        harness.transcription.text = "Fold the emerald map for Tuesday"
        _ = try await dictate(state, audio: Self.makeTone(seconds: 3))
        XCTAssertEqual(state.lastTakeText, "Fold the emerald map for Tuesday")

        // 3. Hold Olive (newest take).
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        harness.transcription.text = "Olive ribbons belong by the window"
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let olive = try XCTUnwrap(state.waitingWords)
        XCTAssertEqual(olive.words, "Olive ribbons belong by the window")

        // 4. Delete Olive -> Violet card returns, but Fold remains Last Take for Copy Last.
        state.discardWaitingWords(olive)
        XCTAssertEqual(state.waitingWords, violet)
        XCTAssertNil(state.heldMenuTake)
        XCTAssertEqual(state.lastTakeText, "Fold the emerald map for Tuesday")
        XCTAssertEqual(state.menuTakes, ["Fold the emerald map for Tuesday"])
        state.copyTake(at: 0)
        XCTAssertEqual(harness.copied.last, "Fold the emerald map for Tuesday")
        state.copyLastDictation()
        XCTAssertEqual(harness.copied.last, "Fold the emerald map for Tuesday")
    }

    func testCopyThenMenuPasteInsertsOnFirstClickWhileShortcutStaysGuarded() async throws {
        let state = try await takeThatMayBeSomebodyElses(recorded: 0.1, cleaned: 0.2)
        let words = "See you all at the station on friday"
        XCTAssertEqual(state.waitingWords?.cause, .otherVoice)

        state.copyWaitingWords()
        XCTAssertEqual(state.waitingWords?.isCopied, true)
        XCTAssertEqual(harness.copied, [words])
        let menuHeld = try XCTUnwrap(state.heldMenuTake)
        XCTAssertEqual(state.menuTake, 0)

        // The keyboard shortcut still only reopens the card and does not paste.
        harness.copyMonitor.onPress?()
        XCTAssertEqual(state.dictationState, .idle)
        var typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)

        // Re-copy on Home and immediately choose Paste last dictation from the menu: one click pastes.
        state.copyWaitingWords()
        let heldAfterCopy = try XCTUnwrap(state.heldMenuTake)
        XCTAssertEqual(heldAfterCopy, menuHeld)
        state.pasteHeldMenuTake(heldAfterCopy)
        try await waitUntil { !state.isRecoveryOperationActive && state.dictationState == .idle }
        typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [words])
        XCTAssertNil(state.waitingWords)
    }

    /// A second style can explain the sound without identifying the speaker.
    /// Repeat the check with a match only after cleaning. Keep spoken variants.
    func testSpokenHoldIgnoresWhisperMarkOnOriginalAndCleanedSound() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        let key = VoiceLockProfileStore.deviceKey(for: "TestMic")
        let anchor = try XCTUnwrap(state.voiceLockProfiles[key])
        let audio = Self.makeTone(seconds: 3)
        let text = "An ordinary sentence with several words"
        acceptEveryCleaning(state)
        for slot in [VoiceLockPrototypeSlot.whispered, .altStyle, .noisyRoom, .quietClose] {
            let extra = VoiceLockPrototype(
                slot: slot, embedding: Array(Self.ownerVoiceprint.reversed()),
                voicedSeconds: 12, rmsDBFS: -30, immutable: true
            )
            let taught = anchor.withMark(extra)
            XCTAssertEqual(taught.effectivePrototypes.count, 2)
            state.voiceLockProfiles[key] = taught
            for onlyAfterCleaning in [false, true] {
                state.cleanerLikenessOfSound = { samples, profile in
                    let cleaned = samples.first.map { abs($0 - 0.77) < 0.01 } == true
                    let matches = !onlyAfterCleaning || cleaned
                    return matches && profile.prototypeEmbeddings.contains(extra.embedding) ? 0.8 : 0.1
                }
                let session = try XCTUnwrap(state.voiceCleanerSource()?.startTake())
                defer { session.cancel() }
                let score = await session.likeness(of: audio)
                XCTAssertEqual(score, slot == .whispered ? 0.1 : 0.8)
                XCTAssertEqual(OtherVoice.waits(text, likeness: score), slot == .whispered)
                XCTAssertEqual(state.voiceLockProfiles[key], taught)
            }
        }
    }

    func testGenuinelyWhisperedOriginalStillSkipsTheSpokenHold() async throws {
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let session = VoiceCleanerSession(
            lookUp: { (cleaner, [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearVoice: { _ in
                var voice = SpeakerConditioning(ownerEmbedding: Self.ownerVoiceprint, fddt: Self.marks(voiced: 15, other: 4))
                voice?.usedWhisperedMark = true
                return voice
            },
            scanLikeness: { _, _ in 0.1 },
            readCleaned: { _, _, _ in throw CancellationError() }
        )
        defer { session.cancel() }
        let score = await session.likeness(of: Self.makeTone(seconds: 3))
        XCTAssertNil(score)
    }

    func testCleanerAndHoldShareOnePairOfLikenessScores() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        let cleaner = try ScriptedCleaner(file: cleanerURL())
        let state = try await enrolledState(enabled: true, cleaner: cleaner)
        harness.transcription.text = "Violet lanterns arrive at Copper Harbor"
        state.cleanerMarksOfSound = { _, _ in Self.marks(voiced: 15, other: 4) }
        let scoreCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        state.cleanerLikenessOfSound = { samples, _ in
            scoreCalls.withLock { $0 += 1 }
            return samples.first.map { abs($0 - 0.77) < 0.01 } == true ? 0.20 : 0.10
        }
        state.cleanerReadSound = { _, _, _ in throw CancellationError() }
        await harness.capture.setBufferedSamples(Self.makeTone(seconds: 3))

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertEqual(state.waitingWords?.cause, .otherVoice)
        XCTAssertEqual(scoreCalls.withLock { $0 }, 2, "cleaning and hold must share one recorded/cleaned score pair")
    }

    private func putSecondEarMarker() throws {
        let folder = OreSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = OreSecondEar.published[0]
        let url = folder.appending(path: file.path)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(file.byteCount))
        try handle.close()
    }

    private nonisolated static func marks(voiced: Int, other: Int) -> [Float] {
        var out: [Float] = []
        for i in 0..<voiced {
            let sim: Float = i < other ? 0.10 : 0.65
            out.append(contentsOf: [sim, sim, 0, 1.0])
        }
        return out
    }

    private static func makeTone(seconds: Int) -> [Float] {
        let n = seconds * 16_000
        return (0..<n).map { i in 0.2 * sinf(2 * .pi * 200 * Float(i) / 16_000) }
    }

    private static func makeVoiceHum(seconds: Int) -> [Float] {
        (0..<(seconds * 16_000)).map { i in
            let t = 2 * Double.pi * 160 * Double(i) / 16_000
            return Float(0.2 * (0.75 * sin(t) + 0.25 * sin(2 * t)))
        }
    }

    private func skipOnIntel() throws {
        #if !arch(arm64)
        throw XCTSkip("only Apple silicon runs SecondEar")
        #endif
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", file: file, line: line)
    }

    // MARK: - Test doubles

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        @discardableResult func increment() -> Int { lock.withLock { n += 1; return n } }
    }

    private final class ScriptedTake: VoiceCleanerTakeBacking, @unchecked Sendable {
        private let lock = NSLock()
        private let queue = DispatchQueue(label: "test.cleaner.take", qos: .utility)
        private var heard = 0
        private var totalAtFinish = 0
        private var cancelled = false
        private let parent: ScriptedCleaner

        var heardCount: Int { lock.withLock { heard } }
        var totalFedAtFinish: Int { lock.withLock { totalAtFinish } }
        var wasCancelled: Bool { lock.withLock { cancelled } }

        init(parent: ScriptedCleaner) {
            self.parent = parent
        }

        func hear(_ samples: [Float]) {
            queue.async { [self] in
                if parent.holdInitialHear {
                    parent.initialHearGate.wait()
                }
                lock.withLock {
                    guard !cancelled else { return }
                    heard += samples.count
                }
            }
        }

        func cleanedSoFar() async -> [Float] { [] }

        func finish(tail: [Float]) async -> [Float]? {
            if let delay = parent.finishDelay {
                try? await Task.sleep(for: delay)
            }
            if parent.holdFinish {
                parent.markFinishInFlight()
                await parent.finishAsyncGate.wait()
            }
            return await withCheckedContinuation { continuation in
                queue.async { [self] in
                    let result: [Float]? = lock.withLock {
                        guard !cancelled, !parent.failFinish else { return nil }
                        totalAtFinish = heard + tail.count
                        return [Float](repeating: 0.77, count: max(OreVoiceCleaner.minimumTakeSamples, totalAtFinish))
                    }
                    continuation.resume(returning: result)
                }
            }
        }

        func cancel() {
            lock.withLock { cancelled = true }
        }
    }

    private final class ScriptedCleaner: VoiceCleanerBacking, @unchecked Sendable {
        struct BeginParams: Equatable {
            let ownerCount: Int
            let piece: Float
            let after: Float
            let threads: Int
        }

        let file: URL
        private let lock = NSLock()
        private var ownerSamples: [Int] = []
        private var takes: [ScriptedTake] = []
        private var params: [BeginParams] = []
        private var ownerActive = false
        private var finishActive = false
        private var _failFinish = false
        private var _finishDelay: Duration?
        private var _holdInitialHear = false
        private var _holdOwner = false
        private var _holdFinish = false

        var failFinish: Bool {
            get { lock.withLock { _failFinish } }
            set { lock.withLock { _failFinish = newValue } }
        }
        var finishDelay: Duration? {
            get { lock.withLock { _finishDelay } }
            set { lock.withLock { _finishDelay = newValue } }
        }
        var holdInitialHear: Bool {
            get { lock.withLock { _holdInitialHear } }
            set { lock.withLock { _holdInitialHear = newValue } }
        }
        var holdOwner: Bool {
            get { lock.withLock { _holdOwner } }
            set { lock.withLock { _holdOwner = newValue } }
        }
        var holdFinish: Bool {
            get { lock.withLock { _holdFinish } }
            set { lock.withLock { _holdFinish = newValue } }
        }
        let initialHearGate = DispatchSemaphore(value: 0)
        let ownerAsyncGate = AsyncGate()
        let finishAsyncGate = AsyncGate()

        var ownerSampleCounts: [Int] { lock.withLock { ownerSamples } }
        var begunTakes: [ScriptedTake] { lock.withLock { takes } }
        var begunParams: [BeginParams] { lock.withLock { params } }
        var ownerInFlight: Bool { lock.withLock { ownerActive } }
        var finishInFlight: Bool { lock.withLock { finishActive } }

        init(file: URL) { self.file = file }

        func releaseInitialHear() {
            holdInitialHear = false
            initialHearGate.signal()
        }

        func releaseOwner() {
            Task { await ownerAsyncGate.open() }
        }

        func markFinishInFlight() {
            lock.withLock { finishActive = true }
        }

        func releaseFinish() {
            Task { await finishAsyncGate.open() }
        }

        func owner(from samples: [Float]) async -> [Float]? {
            lock.withLock {
                ownerSamples.append(samples.count)
                ownerActive = true
            }
            if holdOwner { await ownerAsyncGate.wait() }
            lock.withLock { ownerActive = false }
            return [Float](repeating: 0.25, count: VoiceCleanerOwner.dimension)
        }

        func startStreamingTake(
            owner: [Float],
            pieceSeconds: Float,
            afterSeconds: Float,
            threads: Int
        ) -> (any VoiceCleanerTakeBacking)? {
            let take = ScriptedTake(parent: self)
            lock.withLock {
                takes.append(take)
                params.append(BeginParams(
                    ownerCount: owner.count, piece: pieceSeconds, after: afterSeconds, threads: threads
                ))
            }
            return take
        }

        func rest() {}
    }

    /// An engine that can listen for one voice only once it is loaded.
    private final class LoadingRecognizer: DictationRecognizing, @unchecked Sendable {
        private let loaded = OSAllocatedUnfairLock(initialState: false)
        var isLoaded: Bool {
            get { loaded.withLock { $0 } }
            set { loaded.withLock { $0 = newValue } }
        }
        var hasSpeakerConditioning: Bool { isLoaded }
        var isPrepared: Bool { isLoaded }
        var isBusy: Bool { false }

        func prepare(modelDirectory: URL) async throws {}
        func warmUpInference() async throws {}
        func unload() async {}
        func unloadIfIdle() async -> Bool { false }
        func transcribe(fileURL: URL) async throws -> ASRResult { throw CancellationError() }
        func transcribe(samples: [Float]) async throws -> ASRResult { throw CancellationError() }
        func transcribeTimed(
            samples: [Float],
            speakerConditioning: SpeakerConditioning?,
            marks: Bool,
            shouldYield: @escaping @Sendable () -> Bool
        ) async throws -> ASRResult {
            ASRResult(
                text: "words of the owner", audioDuration: 2, processingDuration: 0,
                usedSpeakerConditioning: speakerConditioning != nil
            )
        }
    }

    private final class RecordingSecondEar: SecondEarReading, @unchecked Sendable {
        private let lock = NSLock()
        private var url = URL(fileURLWithPath: "/")
        private var heard: [[Float]] = []

        var file: URL {
            get { lock.withLock { url } }
            set { lock.withLock { url = newValue } }
        }
        var heardSamples: [[Float]] { lock.withLock { heard } }

        func prepare(isWhole: (@Sendable (Bool) -> Void)?) { isWhole?(true) }

        func read(_ samples: [Float], knowing _: String) async -> String? {
            lock.withLock { heard.append(samples) }
            return "мы идем в магазин"
        }

        func rest() {}
    }

    private actor AsyncGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            opened = true
            let w = waiters
            waiters = []
            w.forEach { $0.resume() }
        }
    }
}

private extension CoreMLSpeakerDiarizer {
    /// Busy the way one look at a long sound is: nothing else gets in.
    func hold(for seconds: TimeInterval, onceHeld: @Sendable () -> Void) {
        onceHeld()
        Thread.sleep(forTimeInterval: seconds)
    }
}
