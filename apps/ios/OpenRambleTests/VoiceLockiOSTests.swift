import DictationCore
import Foundation
import LocalASR
import OpenRambleKit
import XCTest
@testable import OpenRamble

/// Runs something at the moment a voice is being checked.
private actor CheckHook {
    private var work: (@Sendable () async -> Void)?
    func set(_ work: (@Sendable () async -> Void)?) { self.work = work }
    func run() async { await work?() }
}

@MainActor
final class VoiceLockiOSTests: XCTestCase {
    nonisolated private static func unitVector(dominant index: Int) -> [Float] {
        var v = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        v[index] = 1.0
        return v
    }

    private static func voicedSignal(
        durationSeconds: Double,
        amplitude: Float = 0.20,
        fundamentalHz: Double = 150.0
    ) -> [Float] {
        let count = Int(durationSeconds * 16_000.0)
        var out = [Float](repeating: 0, count: count)
        let twoPi = 2.0 * Double.pi
        for i in 0..<count {
            let t = Double(i) / 16_000.0
            let s = 0.75 * sin(twoPi * fundamentalHz * t) + 0.25 * sin(twoPi * fundamentalHz * 2.0 * t)
            out[i] = amplitude * Float(s)
        }
        return out
    }

    /// Frequency-sensitive amplitude-invariant embedder: speaker A (~150 Hz) -> dim 0,
    /// speaker B (~290 Hz) -> dim 1.
    private static func pitchBackend(
        modelReady: Bool = true, onCheck: (@Sendable () async -> Void)? = nil
    ) -> Dictation.VoiceLockBackend {
        let embed: @Sendable ([Float]) -> [Float]? = { samples in
            guard samples.count >= 1_600 else { return nil }
            var crossings = 0
            for i in 1..<samples.count where (samples[i - 1] >= 0) != (samples[i] >= 0) {
                crossings += 1
            }
            let estHz = (Double(crossings) / 2.0) / (Double(samples.count) / 16_000.0)
            return Self.unitVector(dominant: estHz < 220.0 ? 0 : 1)
        }
        return Dictation.VoiceLockBackend(
            isModelReady: { modelReady },
            warmModel: {},
            voiceEmbedding: { samples in embed(samples) },
            voiceSimilarity: { samples, voiceprint in
                await onCheck?()
                guard let emb = embed(samples) else { return nil }
                let sim = SpeakerClustering.cosineSimilarity(emb, voiceprint)
                return (whole: sim, maxSubWindow: sim)
            },
            voiceScan: { samples, voiceprint in
                await onCheck?()
                let step = 1_280 // 80 ms
                guard samples.count >= step else { return nil }
                let nSteps = samples.count / step
                var curve: [Float] = []
                curve.reserveCapacity(nSteps)
                var sum: Float = 0
                for t in 0..<nSteps {
                    let slice = Array(samples[(t * step)..<((t + 1) * step)])
                    var crossings = 0
                    for i in 1..<slice.count where (slice[i - 1] >= 0) != (slice[i] >= 0) {
                        crossings += 1
                    }
                    let estHz = (Double(crossings) / 2.0) / (Double(slice.count) / 16_000.0)
                    let emb = Self.unitVector(dominant: estHz < 220.0 ? 0 : 1)
                    let sim = SpeakerClustering.cosineSimilarity(emb, voiceprint)
                    curve.append(sim)
                    sum += sim
                }
                return VoiceLockSpeakerScan(
                    wholeSimilarity: sum / Float(nSteps),
                    stepSimilarities: curve
                )
            }
        )
    }

    func testAnotherSpeakerIsNotPreviewedBeforeTheFinalDecision() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.hasReader = true
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        for (sample, shouldShow) in [(Self.voicedSignal(durationSeconds: 4.2, fundamentalHz: 290), false), (owner, true)] {
            rig.recorder.recordedSamples = sample
            await app.start()
            let live = try XCTUnwrap(app.live)
            for _ in 0..<125 where live.text.isEmpty {
                try await Task.sleep(for: .milliseconds(2))
            }
            await live.idle()
            XCTAssertEqual(!live.text.isEmpty, shouldShow)
            await app.finish()
            XCTAssertEqual(rig.store.takes.last?.hasWords, shouldShow)
            XCTAssertEqual(rig.store.takes.last?.leftOutByLock, !shouldShow)
        }
    }

    func testMixedSpeechKeepsOnlyMatchingWordsAndTimesInBothRecordingFlows() async throws {
        var copies: [String] = []
        let rig = await Rig(engine: TimedFakeEngine(), voiceLockBackend: Self.pitchBackend(), autoCopy: { copies.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.copiesEachTake = true
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        // "Hello" is the owner. A different speaker says "there, world".
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 0.48)
            + Self.voicedSignal(durationSeconds: 1.52, fundamentalHz: 290)
        await app.start()
        await app.finish()
        let take = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(take.text, "Hello")
        XCTAssertEqual(rig.store.times(for: take.id).map(\.text), ["hello"])
        await app.continueRecording(take.id)
        await app.finish()
        XCTAssertEqual(rig.store.take(take.id)?.text, "Hello\n\nHello")
        XCTAssertEqual(rig.store.times(for: take.id).map(\.text), ["hello", "hello"])
        XCTAssertEqual(copies, ["Hello", "Hello\n\nHello"])
        app.voiceLockEnabled = false
        await app.start()
        await app.finish()
        XCTAssertEqual(rig.store.takes.last?.text, "Hello there, world")
    }

    private func teachOwner(_ rig: Rig) async throws {
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await rig.dictation.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
    }

    override func setUp() async throws {
        Dictation.removeLeftSound()
    }

    func testASilentTakeIsNotCalledAnotherVoice() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        try await teachOwner(rig)
        await rig.engine.say("")
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(rig.store.takes.last?.state, .silent)
        XCTAssertNotEqual(rig.store.takes.last?.voiceLockSuppressed, true)
    }

    func testChangingTheLockDoesNotExposeAnEarlierProtectedRecordingOrAddition() async throws {
        var copies: [String] = []
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { copies.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        app.copiesEachTake = true
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 2, fundamentalHz: 290)
        await rig.engine.say("Not mine")
        await app.start()
        app.voiceLockEnabled = false
        await app.finish()
        assertOnlySound(try XCTUnwrap(rig.store.takes.last), in: rig)
        let base = Take(duration: 2, text: "Keep this", state: .written)
        rig.store.insert(base)
        app.voiceLockEnabled = true
        await app.continueRecording(base.id)
        app.voiceLockEnabled = false
        await app.finish()
        XCTAssertEqual(rig.store.take(base.id), base)
        XCTAssertTrue(copies.isEmpty)
        await app.start()
        await app.finish()
        XCTAssertEqual(copies, ["Not mine"])
    }

    func testUnmatchedAdditionLeavesTheOriginalAloneWithoutAClipboard() async throws {
        var copies: [String] = []
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { copies.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.copiesEachTake = false
        app.voiceLockEnabled = true
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            await app.start()
            await app.finish()
            await app.waitForVoiceLockEnrollment()
        }
        let base = try XCTUnwrap(rig.store.takes.last)
        let original = try Data(contentsOf: XCTUnwrap(rig.store.audioURL(for: base)))
        app.copiesEachTake = true
        rig.recorder.seconds = 2.5
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 2.5, fundamentalHz: 290)
        await rig.engine.say("cobalt")
        await app.continueRecording(base.id)
        await app.finish()
        let saved = try XCTUnwrap(rig.store.take(base.id))
        XCTAssertEqual(saved.text, base.text)
        XCTAssertEqual(saved.duration, base.duration)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(rig.store.audioURL(for: saved))), original)
        XCTAssertTrue(copies.isEmpty)
        XCTAssertNil(saved.pendingContinuation)
        let reloaded = try XCTUnwrap(TakeStore(root: rig.root).take(base.id))
        XCTAssertEqual(reloaded.text, base.text)
        XCTAssertEqual(reloaded.audioFileName, base.audioFileName)
        XCTAssertNil(reloaded.pendingContinuation)
        XCTAssertNil(rig.store.pendingAudioURL(for: saved))
        XCTAssertEqual(saved, base)
        // The addition's sound is a recording of its own, with no words.
        let addition = try XCTUnwrap(rig.store.takes.last)
        XCTAssertNotEqual(addition.id, base.id)
        assertOnlySound(addition, in: rig)
    }

    /// A recording of the owner, and the owner's voice taught.
    private func ownersTake(in rig: Rig) async throws -> Take {
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = owner
        await app.start()
        await app.finish()
        let base = try XCTUnwrap(rig.store.takes.last)
        XCTAssertTrue(base.hasWords)
        rig.recorder.seconds = 2.5
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 2.5, fundamentalHz: 290)
        await rig.engine.say("cobalt")
        return base
    }

    func testARejectedAdditionThatCannotBeSavedStaysPendingAndIsTriedAgain() async throws {
        let gate = CheckHook()
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(onCheck: { await gate.run() }), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let base = try await ownersTake(in: rig)
        let root = rig.root
        // The index cannot be written from the moment the voice is checked.
        await gate.set { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path) }
        await app.continueRecording(base.id)
        await app.finish()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        await gate.set(nil)

        let held = try XCTUnwrap(rig.store.take(base.id))
        XCTAssertNotNil(held.pendingContinuation, "still the addition it was")
        XCTAssertNotNil(rig.store.pendingAudioURL(for: held))
        XCTAssertEqual(rig.store.takes.count, 1)
        let onDisk = try XCTUnwrap(TakeStore(root: root).take(base.id))
        XCTAssertEqual(onDisk.pendingContinuation, held.pendingContinuation, "and a relaunch finds it too")

        app.voiceLockEnabled = false
        await rig.engine.say("cobalt")
        await app.finishContinuation(base.id)
        XCTAssertNil(rig.store.take(base.id)?.pendingContinuation)
        XCTAssertEqual(rig.store.take(base.id)?.text, base.text)
        let addition = try XCTUnwrap(rig.store.takes.last)
        XCTAssertNotEqual(addition.id, base.id)
        assertOnlySound(addition, in: rig)
        await rig.engine.say("cobalt")
        await app.write(addition.id)
        assertOnlySound(try XCTUnwrap(rig.store.take(addition.id)), in: rig)
        let reloaded = TakeStore(root: root)
        XCTAssertEqual(reloaded.takes.map(\.id), rig.store.takes.map(\.id))
        XCTAssertNil(reloaded.take(base.id)?.pendingContinuation)
        assertOnlySound(try XCTUnwrap(reloaded.take(addition.id)), in: rig)
    }

    func testDeletingTheTakeWhileItsAdditionIsCheckedLeavesNothingBehind() async throws {
        let gate = CheckHook()
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(onCheck: { await gate.run() }), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let base = try await ownersTake(in: rig)
        let store = rig.store
        await gate.set { await MainActor.run { store.delete(base.id) } }
        await app.continueRecording(base.id)
        await app.finish()
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)
        XCTAssertTrue(left.isEmpty, "the person deleted the take, additions included")
    }

    /// Voice Lock can miss its own person: a whisper, one short word, a
    /// microphone that changed halfway. The sound must outlive the mistake.
    private func assertOnlySound(_ take: Take, in rig: Rig, line: UInt = #line) {
        XCTAssertTrue(take.leftOutByLock, line: line)
        XCTAssertEqual(take.text, "", line: line)
        XCTAssertTrue(rig.store.times(for: take.id).isEmpty, line: line)
        let audio = rig.store.audioURL(for: take)
        XCTAssertTrue(audio.map { FileManager.default.fileExists(atPath: $0.path) } ?? false, line: line)
    }

    func testAWordInTheOwnersVoiceTooShortToMatchKeepsItsSoundAndCanBeTriedAgain() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        rig.recorder.seconds = 1
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 0.3) + [Float](repeating: 0, count: 11_200)
        await rig.engine.say("Yes")
        await app.start()
        await app.finish()
        let take = try XCTUnwrap(rig.store.takes.last)
        assertOnlySound(take, in: rig)
        XCTAssertEqual(take.wordlessTitle, String(localized: "Your voice wasn’t heard"), "a word was heard and refused")
        assertOnlySound(try XCTUnwrap(TakeStore(root: rig.root).take(take.id)), in: rig)
        await app.write(take.id)
        assertOnlySound(try XCTUnwrap(rig.store.take(take.id)), in: rig)
    }

    /// Without a word nobody was compared: it may have been a room, a breath or a whisper.
    func testNobodyIsRefusedWhereNoWordWasHeard() async throws {
        for keeps in [Dictation.KeepDictations.forever, .never] {
            let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
            defer { rig.clean() }
            let app = rig.dictation
            let owner = Self.voicedSignal(durationSeconds: 4.2)
            for _ in 0..<3 {
                _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
            }
            app.keepDictations = keeps
            rig.recorder.recordedSamples = (0..<48_000).map { $0.isMultiple(of: 2) ? 0.001 : -0.001 }
            await rig.engine.say("")
            await app.start()
            await app.finish()
            let take = try XCTUnwrap(rig.store.takes.last)
            assertOnlySound(take, in: rig)
            XCTAssertEqual(take.wordlessTitle, String(localized: "No words were heard in this recording."))
            if keeps == .never { XCTAssertEqual(app.notice, .message(take.wordlessTitle)) }
            var older = take
            older.isVoiceRefused = nil
            XCTAssertEqual(older.wordlessTitle, String(localized: "Your voice wasn’t heard"), "nobody looked at that time")
        }
    }

    /// The lock can miss its own person, so the sound outlives the mistake
    /// under "Never" too: until the app is started again.
    func testUnderNeverTheSoundTheLockLeftOutStaysUntilTheNextStart() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        app.keepDictations = .never
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 2, fundamentalHz: 290)
        await rig.engine.say("Not mine")
        await app.start()
        await app.finish()
        let left = try XCTUnwrap(rig.store.takes.first)
        assertOnlySound(left, in: rig)
        XCTAssertTrue(app.staysUntilClosed(left), "and the page says so")
        XCTAssertNil(app.stageResult)
        XCTAssertEqual(app.notice, .message(String(localized: "Your voice wasn’t heard")))
        app.handleApplicationState(active: false)
        app.handleApplicationState(active: true)
        XCTAssertEqual(rig.store.takes.map(\.id), [left.id])

        app.voiceLockEnabled = false
        await app.start()
        await app.finish()
        XCTAssertEqual(rig.store.takes.map(\.id), [left.id], "one with words goes at once")

        let store = TakeStore(root: rig.root)
        _ = Dictation(
            store: store, writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())), recorder: FakeRecorder(),
            liveActivity: nil, defaults: rig.defaults, keyboardContainer: rig.group,
            spotlight: rig.spotlight.shelf, oldVault: rig.oldVault, autoCopy: { _ in }
        )
        XCTAssertTrue(store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.audioFolder.path), [])
    }

    /// Only a dictation from the watch can be added to under "Never". It keeps
    /// its own hour; what the lock left out of it is a recording of its own.
    func testUnderNeverAnAdditionTheLockLeftOutStaysToo() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        var base = try await ownersTake(in: rig)
        base.fromWatch = true
        base.countsFrom = .now
        rig.store.update(base)
        await app.continueRecording(base.id)
        app.keepDictations = .never
        await app.finish()
        XCTAssertEqual(rig.store.take(base.id)?.text, base.text)
        XCTAssertNil(rig.store.take(base.id)?.pendingContinuation)
        XCTAssertFalse(app.staysUntilClosed(base))
        let addition = try XCTUnwrap(rig.store.takes.first { $0.id != base.id })
        assertOnlySound(addition, in: rig)
        XCTAssertTrue(app.staysUntilClosed(addition))
        XCTAssertEqual(app.notice, .message(String(localized: "Your voice wasn’t heard")))
    }

    func testKeyboardRejectsAnUnmatchedVoiceAndNeverOffersIt() async throws {
        var copies: [String] = []
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { copies.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        app.copiesEachTake = true
        app.showRecentDictationsOnKeyboard = true
        rig.recorder.seconds = 2.5
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 2.5, fundamentalHz: 290)
        await rig.engine.say("cobalt")
        await app.startForKeyboard()
        let id = try XCTUnwrap(app.recordingID)
        await app.toggle()
        XCTAssertTrue(copies.isEmpty)
        XCTAssertNil(app.stageResult)
        assertOnlySound(try XCTUnwrap(rig.store.take(id)), in: rig)
        assertOnlySound(try XCTUnwrap(TakeStore(root: rig.root).take(id)), in: rig)
        XCTAssertNil(KeyboardBridge.consumePendingInsertion(container: rig.group))
        XCTAssertTrue(KeyboardBridge.loadSnapshot(container: rig.group).recentTakes.isEmpty)
        XCTAssertEqual(app.wordsArrived, 0)
    }

    /// Headphones put on in the middle of a take used to end it.
    func testTheTakeGoesOnWhenTheMicrophoneChanges() async throws {
        let owner = Self.voicedSignal(durationSeconds: 4.2, amplitude: 0.20, fundamentalHz: 150)
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        app.voiceLockEnabled = true
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: try XCTUnwrap(rig.recorder.activeInputDeviceUID)).get()
        }
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = owner
        await rig.engine.say("Both microphones hear one voice.")
        await app.start()
        rig.recorder.activeInputDeviceUID = "AirPods"
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(app.isRecording)
        await app.finish()
        XCTAssertEqual(rig.store.takes.last?.text, "Both microphones hear one voice.")
    }

    func testVoiceLockDefaultsOffEnrollsTwelveSecondsGatesStrangerAndResets() async {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }

        XCTAssertFalse(rig.dictation.voiceLockEnabled)
        XCTAssertNil(rig.dictation.voiceLockProfile)

        rig.dictation.voiceLockEnabled = true
        XCTAssertTrue(rig.defaults.bool(forKey: Dictation.voiceLockKey))

        let userClip = Self.voicedSignal(durationSeconds: 4.2, amplitude: 0.20, fundamentalHz: 150.0)
        let quietUserClip = Self.voicedSignal(durationSeconds: 2.5, amplitude: 0.008, fundamentalHz: 150.0)
        let strangerClip = Self.voicedSignal(durationSeconds: 2.5, amplitude: 0.20, fundamentalHz: 290.0)

        rig.recorder.activeInputDeviceUID = "iPhoneBuiltInMic"
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = userClip
        await rig.engine.say("Ship the iPhone release.")

        // 1. First three ~4.2 s takes enroll >= 12 s silently while staying fail-open.
        for i in 1...3 {
            await rig.dictation.start()
            await rig.dictation.finish()
            await rig.dictation.waitForVoiceLockEnrollment()
            XCTAssertEqual(rig.dictation.wordsArrived, i)
        }
        XCTAssertEqual(rig.dictation.voiceLockProfile?.isReady, true)
        XCTAssertEqual(rig.dictation.voiceLockProfile?.enrolledDeviceUID, "iPhoneBuiltInMic")

        // 2. Same speaker (normal & quiet amplitude-invariant) passes cleanly.
        rig.recorder.seconds = 2.5
        rig.recorder.recordedSamples = quietUserClip
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(rig.dictation.wordsArrived, 4)

        // A rejected voice leaves its sound in History and none of its words.
        let accepted = rig.store.takes.filter(\.hasWords)
        rig.recorder.recordedSamples = strangerClip
        await rig.engine.say("Can I get an oat latte?")
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(rig.dictation.wordsArrived, 4)
        XCTAssertEqual(rig.store.takes.filter(\.hasWords), accepted)
        assertOnlySound(try! XCTUnwrap(rig.store.takes.last), in: rig)

        // Without explicit teaching an unknown microphone cannot enroll a stranger.
        rig.recorder.activeInputDeviceUID = "AirPodsPro:HFP"
        rig.recorder.recordedSamples = strangerClip
        await rig.dictation.start()
        await rig.dictation.finish()
        await rig.dictation.waitForVoiceLockEnrollment()
        XCTAssertEqual(rig.dictation.wordsArrived, 4)
        XCTAssertEqual(rig.store.takes.filter(\.hasWords), accepted)
        assertOnlySound(try! XCTUnwrap(rig.store.takes.last), in: rig)
        XCTAssertNil(rig.dictation.voiceLockProfile(forDeviceUID: "AirPodsPro:HFP"))
        XCTAssertEqual(rig.dictation.voiceLockProfile(forDeviceUID: "iPhoneBuiltInMic")?.isReady, true)

        // Switching back to BuiltInMic immediately resumes filtering strangers.
        rig.recorder.activeInputDeviceUID = "iPhoneBuiltInMic"
        rig.recorder.recordedSamples = strangerClip
        await rig.engine.say("Stranger back on built in.")
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(rig.dictation.wordsArrived, 4)
        XCTAssertEqual(rig.store.takes.filter(\.hasWords), accepted)
        assertOnlySound(try! XCTUnwrap(rig.store.takes.last), in: rig)

        // Keyboard snapshot excludes recent dictations by default.
        XCTAssertFalse(rig.dictation.showRecentDictationsOnKeyboard)
        XCTAssertTrue(KeyboardBridge.loadSnapshot(container: rig.group).recentTakes.isEmpty)

        // 5. 1-click Reset wipes the stored voiceprint file completely.
        rig.dictation.resetVoiceLockProfile()
        XCTAssertNil(rig.dictation.voiceLockProfile)
        let profileFile = rig.root.appending(path: "voice-lock-profile.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: profileFile.path))
    }

    /// Taught on the iPhone, then headphones go in: the same voice is known
    /// there too, and nothing is learned behind the person's back.
    func testAVoiceTaughtHereIsKnownOnHeadphonesAndNothingElseIsLearned() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 { _ = try await app.learnSample(owner, deviceUID: "iPhoneBuiltInMic").get() }

        rig.recorder.activeInputDeviceUID = "AirPods"
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 4.2, fundamentalHz: 290)
        await rig.engine.say("Not mine")
        await app.start()
        await app.finish()
        await app.waitForVoiceLockEnrollment()
        XCTAssertEqual(app.wordsArrived, 0)
        assertOnlySound(try XCTUnwrap(rig.store.takes.last), in: rig)

        rig.recorder.recordedSamples = owner
        await rig.engine.say("Mine")
        for spoken in 1...3 {
            await app.start()
            await app.finish()
            await app.waitForVoiceLockEnrollment()
            XCTAssertEqual(app.wordsArrived, spoken)
            XCTAssertEqual(rig.store.takes.last?.text, "Mine")
        }
        XCTAssertEqual(Array(app.voiceLockProfiles.keys), ["iPhoneBuiltInMic"])
        XCTAssertEqual(app.voiceLockProfile?.sampleCount, 3)
    }

    /// "Teach again" on another microphone replaces the voice everywhere: an
    /// old voice must not stay behind on a microphone that is unplugged.
    func testAVoiceTaughtAgainIsTheOnlyOneHoweverItWasTaught() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        defer { app.resetVoiceLockTeachingUI() }
        for _ in 0..<3 {
            _ = try await app.learnSample(Self.voicedSignal(durationSeconds: 4.2), deviceUID: "iPhoneBuiltInMic").get()
        }
        rig.recorder.activeInputDeviceUID = "AirPods"
        // Without `fresh` a known voice is a known voice, on any microphone.
        app.startVoiceLockTeaching()
        for _ in 0..<2_000 where app.voiceLockTeachingState != .completed { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(app.voiceLockTeachingState, .completed)
        XCTAssertEqual(Array(app.voiceLockProfiles.keys), ["iPhoneBuiltInMic"])
        app.resetVoiceLockTeachingUI()
        for _ in 0..<50 where !rig.recorder.discarded { try await Task.sleep(for: .milliseconds(10)) }

        let another = Self.voicedSignal(durationSeconds: 4.2, fundamentalHz: 290)
        rig.recorder.heard = [another, another, another]
        app.startVoiceLockTeaching(fresh: true)
        for _ in 0..<2_000 where app.voiceLockTeachingState != .completed { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(app.voiceLockTeachingState, .completed)
        XCTAssertEqual(Array(app.voiceLockProfiles.keys), ["AirPods"])
    }

    func testResetDuringATakeKeepsThatAudioOutOfTheNewProfile() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let dictation = rig.dictation
        dictation.copiesEachTake = false
        dictation.voiceLockEnabled = true
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 4.2)
        await rig.engine.say("An ordinary take.")

        await dictation.start()
        let id = try XCTUnwrap(dictation.recordingID)
        dictation.resetVoiceLockProfile()
        await dictation.finish()
        await dictation.waitForVoiceLockEnrollment()
        XCTAssertNil(dictation.voiceLockProfile)
        XCTAssertEqual(rig.store.take(id)?.hasWords, true)

        // Rewriting the saved take cannot re-enroll audio from before Reset.
        await dictation.write(id, copies: false)
        await dictation.waitForVoiceLockEnrollment()
        XCTAssertNil(dictation.voiceLockProfile)

        // Re-enable learning explicitly after deleting the profile.
        dictation.voiceLockEnabled = true
        await dictation.start()
        await dictation.finish()
        await dictation.waitForVoiceLockEnrollment()
        XCTAssertNotNil(dictation.voiceLockProfile)
    }

    func testTurningVoiceLockOnDoesNotEnrollAnExistingRecording() async {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        rig.dictation.copiesEachTake = false
        rig.recorder.seconds = 4.2
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 4.2)
        await rig.engine.say("An ordinary take.")
        for initiallyEnabled in [false, true] {
            rig.dictation.voiceLockEnabled = initiallyEnabled
            await rig.dictation.start()
            rig.dictation.voiceLockEnabled = false
            rig.dictation.voiceLockEnabled = true
            await rig.dictation.finish()
            await rig.dictation.waitForVoiceLockEnrollment()
            XCTAssertNil(rig.dictation.voiceLockProfile)
        }
    }

    func testVoiceLockFailsOpenWhenSpeakerModelNotDownloaded() async {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(modelReady: false))
        defer { rig.clean() }

        rig.dictation.voiceLockEnabled = true
        rig.recorder.seconds = 2.5
        rig.recorder.recordedSamples = Self.voicedSignal(durationSeconds: 2.5, amplitude: 0.20, fundamentalHz: 290.0)
        await rig.engine.say("Always fail open without speaker model.")

        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(rig.dictation.wordsArrived, 1)
        XCTAssertNil(rig.dictation.voiceLockProfile)
    }

    func testKeyboardUsesTheHostForProtectedDictationAndHonorsCover() async {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        rig.dictation.showRecentDictationsOnKeyboard = true
        rig.dictation.coverHistoryText = true
        rig.dictation.voiceLockEnabled = true
        let snapshot = KeyboardBridge.loadSnapshot(container: rig.group)
        XCTAssertFalse(snapshot.showsRecentTakes == true)
        XCTAssertTrue(snapshot.requiresHostDictation == true)
        rig.dictation.voiceLockEnabled = false
        rig.dictation.coverHistoryText = false
        let updated = KeyboardBridge.loadSnapshot(container: rig.group)
        XCTAssertTrue(updated.showsRecentTakes == true)
        XCTAssertFalse(updated.requiresHostDictation == true)
    }

    func testKeyboardExtensionStaysUntouchedAndFreeOfVoiceLockCoreML() throws {
        // Explicit jetsam safety guard: the iOS Keyboard Extension (~48-70 MB limit)
        // must never load WeSpeaker CoreML or VoiceLock gating.
        let keyboardDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Keyboard", directoryHint: .isDirectory)
        let files = try FileManager.default.contentsOfDirectory(
            at: keyboardDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(source.contains("CoreMLSpeakerDiarizer"), "\(file.lastPathComponent) must not load CoreMLSpeakerDiarizer")
            XCTAssertFalse(source.contains("VoiceLockGate"), "\(file.lastPathComponent) must not run VoiceLockGate")
            XCTAssertFalse(source.contains("wespeaker"), "\(file.lastPathComponent) must not reference wespeaker")
        }
    }

    func testIdleMicrophoneDoesNotLoseCompletedTeachingOrTransferItToHeadphones() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: "iPhoneBuiltInMic").get()
        }
        XCTAssertTrue(app.isVoiceLockActiveForCurrentMicrophone)
        rig.recorder.activeInputDeviceUID = nil // iOS deactivates AVAudioSession
        XCTAssertTrue(app.isVoiceLockActiveForCurrentMicrophone)
        XCTAssertNil(app.voiceLockProfile(forDeviceUID: nil), "Never condition an unknown recording")
        rig.recorder.activeInputDeviceUID = "AirPods"
        XCTAssertTrue(app.isVoiceLockActiveForCurrentMicrophone, "the voice is known, only not from here")
        XCTAssertNil(app.voiceLockProfileForActiveDevice)
    }

    func testInterruptedTeachingReleasesMicAndResumesTheSavedProgress() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        defer { app.resetVoiceLockTeachingUI() }
        let owner = Self.voicedSignal(durationSeconds: 3.6)
        rig.recorder.heard = [owner, owner]
        app.startVoiceLockTeaching()
        for _ in 0..<2_000 where app.voiceLockProfile?.sampleCount != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(app.voiceLockProfile?.sampleCount, 2)
        rig.recorder.onInterruption?()
        for _ in 0..<50 where !rig.recorder.discarded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(rig.recorder.discarded)
        if case .listening = app.voiceLockTeachingState { XCTFail("Listening after interruption") }
        app.startVoiceLockTeaching()
        for _ in 0..<2_000 where app.voiceLockTeachingState != .completed {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(app.voiceLockTeachingState, .completed)
        XCTAssertTrue(app.isVoiceLockActiveForCurrentMicrophone)
    }

    func testUnavailableMicrophoneLeavesTeachingRetryable() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        rig.recorder.failure = RecordingError.couldNotStart("No input")
        rig.dictation.startVoiceLockTeaching()
        try await Task.sleep(for: .milliseconds(100))
        if case .listening = rig.dictation.voiceLockTeachingState { XCTFail("No live audio stream") }
    }

    func testLeavingDuringTeachingStopsCaptureWithoutAbandoningTheProfile() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        defer { app.resetVoiceLockTeachingUI() }
        rig.recorder.heard = [Self.voicedSignal(durationSeconds: 3.6)]
        app.startVoiceLockTeaching()
        for _ in 0..<2_000 where app.voiceLockProfile == nil { try await Task.sleep(for: .milliseconds(10)) }
        app.handleBackgrounded()
        for _ in 0..<50 where !rig.recorder.discarded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(rig.recorder.discarded)
        XCTAssertEqual(app.voiceLockProfile?.sampleCount, 1)
        if case .listening = app.voiceLockTeachingState { XCTFail("Still teaching in the background") }
    }

    func testTeachingWithNoSpeechOffersRetryAndDoesNotEnroll() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        defer { app.resetVoiceLockTeachingUI() }
        rig.recorder.heard = Array(repeating: quiet(seconds: 3.5), count: 6)
        // The fake delivers 21 seconds at once. Wait for all three speech
        // checks to release the microphone, even on a slow debug simulator.
        let stopped = expectation(description: "Voice Lock released the microphone")
        rig.recorder.onDiscard = { stopped.fulfill() }
        app.startVoiceLockTeaching()
        let result = await XCTWaiter.fulfillment(of: [stopped], timeout: 15)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(app.voiceLockTeachingState, .failed(.silence))
        XCTAssertNil(app.voiceLockProfile)
        XCTAssertFalse(app.voiceLockEnabled)
    }

    func testTeachingCannotStealTheMicrophoneOrBeInterruptedByADictationShortcut() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        defer { app.resetVoiceLockTeachingUI() }
        rig.recorder.heard = []
        app.startVoiceLockTeaching()
        for _ in 0..<100 where rig.recorder.url == nil { try await Task.sleep(for: .milliseconds(10)) }
        let url = try XCTUnwrap(rig.recorder.url)
        app.startVoiceLockTeaching()
        await app.start()
        XCTAssertEqual(rig.recorder.url, url)
        XCTAssertFalse(app.isRecording)
        // A press that does nothing and says nothing reads as a broken button.
        XCTAssertEqual(app.notice, .message(String(localized: "Learning your voice: \(0) of 12 seconds.")))
        rig.recorder.onInterruption?()
        for _ in 0..<100 where !rig.recorder.discarded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(rig.recorder.discarded)
    }

    func testCancelledRetrainingKeepsWorkingProfile() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }
        let app = rig.dictation
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await app.learnSample(owner, deviceUID: "iPhoneBuiltInMic").get()
        }
        rig.recorder.heard = [owner]
        app.startVoiceLockTeaching(fresh: true)
        try await Task.sleep(for: .milliseconds(200))
        app.resetVoiceLockTeachingUI()
        XCTAssertTrue(app.isVoiceLockActiveForCurrentMicrophone)
        XCTAssertEqual(app.voiceLockProfile?.sampleCount, 3)
    }

    func testActiveVoiceLockTeachingEnrollsAutoEnablesAndReportsRejections() async {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend())
        defer { rig.clean() }

        XCTAssertFalse(rig.dictation.voiceLockEnabled)
        let quiet = Self.voicedSignal(durationSeconds: 3.0, amplitude: 0.0005, fundamentalHz: 150.0)
        let owner = Self.voicedSignal(durationSeconds: 4.2, amplitude: 0.20, fundamentalHz: 150.0)
        let stranger = Self.voicedSignal(durationSeconds: 4.2, amplitude: 0.20, fundamentalHz: 290.0)

        let quietResult = await rig.dictation.learnSample(quiet, deviceUID: "iPhoneMic")
        if case let .failure(reason) = quietResult {
            XCTAssertEqual(reason as? VoiceLockEnrollmentRejection, .tooQuiet)
        } else { XCTFail("Expected rejection") }

        let first = await rig.dictation.learnSample(owner, deviceUID: "iPhoneMic")
        XCTAssertTrue((try? first.get()) != nil)
        XCTAssertFalse(rig.dictation.voiceLockEnabled)

        let conflict = await rig.dictation.learnSample(stranger, deviceUID: "iPhoneMic")
        if case let .failure(reason) = conflict {
            XCTAssertEqual(reason as? VoiceLockEnrollmentRejection, .anotherVoice)
        } else { XCTFail("Expected rejection") }

        _ = await rig.dictation.learnSample(owner, deviceUID: "iPhoneMic")
        let finished = await rig.dictation.learnSample(owner, deviceUID: "iPhoneMic")
        XCTAssertEqual((try? finished.get())?.isReady, true)
        XCTAssertTrue(rig.dictation.voiceLockEnabled)
    }

    /// Without its model the lock cannot say whose words these are. The reason
    /// stays with the dictation, and so does its sound, under "Never" too.
    func testWhatTheLockCouldNotCompareSaysWhyAndCanBeTriedAgain() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await rig.dictation.learnSample(owner, deviceUID: "iPhoneBuiltInMic").get()
        }
        func open(modelReady: Bool) async -> Dictation {
            let app = Dictation(
                store: rig.store, writer: Writer(transcriber: LocalTranscriber(engine: rig.engine)), recorder: rig.recorder,
                liveActivity: nil, defaults: rig.defaults, keyboardContainer: rig.group,
                voiceLockBackend: Self.pitchBackend(modelReady: modelReady), spotlight: rig.spotlight.shelf,
                oldVault: rig.oldVault, autoCopy: { _ in }
            )
            await app.modelBecameReady(at: rig.root)
            return app
        }
        rig.recorder.recordedSamples = owner
        await rig.engine.say("Mine")
        let reason = String(localized: "Voice Lock is unavailable. Check Voice Lock in Settings.")
        for keeping in [Dictation.KeepDictations.forever, .never] {
            let without = await open(modelReady: false)
            without.keepDictations = keeping
            await without.start()
            await without.finish()
            let held = try XCTUnwrap(rig.store.takes.last)
            XCTAssertEqual(held.state, .failed(reason))
            XCTAssertEqual(held.text, "")
            XCTAssertFalse(held.leftOutByLock, "nobody said that it was another voice")

            let with = await open(modelReady: true)
            XCTAssertNotNil(rig.store.audioURL(for: held))
            await with.write(held.id)
            XCTAssertEqual(with.lastWritten, held.id)
        }
    }

    /// The same for something added to a dictation: it waits beside it.
    func testAnAdditionTheLockCouldNotCompareWaits() async throws {
        let rig = await Rig(voiceLockBackend: Self.pitchBackend(), autoCopy: { _ in })
        defer { rig.clean() }
        let owner = Self.voicedSignal(durationSeconds: 4.2)
        for _ in 0..<3 {
            _ = try await rig.dictation.learnSample(owner, deviceUID: "iPhoneBuiltInMic").get()
        }
        rig.recorder.recordedSamples = owner
        await rig.engine.say("The plan")
        await rig.dictation.start()
        await rig.dictation.finish()
        let take = try XCTUnwrap(rig.store.takes.last)
        let app = Dictation(
            store: rig.store, writer: Writer(transcriber: LocalTranscriber(engine: rig.engine)), recorder: rig.recorder,
            liveActivity: nil, defaults: rig.defaults, keyboardContainer: rig.group,
            voiceLockBackend: Self.pitchBackend(modelReady: false), autoCopy: { _ in }
        )
        await app.modelBecameReady(at: rig.root)
        await app.continueRecording(take.id)
        await app.finish()
        let after = try XCTUnwrap(rig.store.take(take.id))
        XCTAssertEqual(after.text, take.text)
        XCTAssertNotNil(rig.store.pendingAudioURL(for: after))
        XCTAssertEqual(rig.store.takes.count, 1)
        // Choosing "Never" would delete it, so Settings asks first.
        XCTAssertTrue(app.deletesDictations(keeping: .never))
    }
}

private extension Dictation {
    func learnSample(_ samples: [Float], deviceUID: String) async -> Result<VoiceLockProfile, Error> {
        do {
            return .success(try await learnVoice(
                samples, deviceUID: deviceUID, previous: voiceLockProfile(forDeviceUID: deviceUID), replacing: false
            ))
        } catch { return .failure(error) }
    }
}
