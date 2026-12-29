import XCTest
@testable import DictationCore

final class UsualVoiceTests: XCTestCase {
    private let sample = Date(timeIntervalSince1970: 1_000), other = Date(timeIntervalSince1970: 2_000)

    /// - Parameter others: how many of the steps are somebody else's.
    private func take(_ likeness: Float, steps: Int = 40, others: Int = 0) -> LeadingEarSource.Voice {
        .init(mark: [], lock: (0..<steps).flatMap { $0 < others ? [Float(0.1), 0.1, 0, 1] : [likeness, likeness, 0, 1] })
    }

    private func isProven(after takes: [LeadingEarSource.Voice]) -> Bool {
        var usual = UsualVoice(of: sample)
        takes.forEach { usual.hear($0, of: sample) }
        return usual.isProven(for: sample)
    }

    @MainActor
    func testOrdinaryLockedTakesTeachTheirOwnMicrophoneAfterAnInputChange() async throws {
        let capture = FakeCapture()
        let sound = [Float](repeating: 0.2, count: 32_000)
        let voice = take(0.6)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in
                UsualVoice.Reading.current?.record(voice)
                return ASRResult(text: "today is friday", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        var key = "A"
        controller.takeMicrophone = { key }
        controller.voiceSampleDate = { [sample, other] in $0 == "A" ? sample : other }
        controller.onStateChange = { if $0 == .inserting { key = "B" } }
        var usual: [String: UsualVoice] = [:]
        controller.onConditionedTake = { [sample, other] reading in
            XCTAssertEqual(reading.microphone, "A")
            XCTAssertEqual(reading.sample, sample)
            XCTAssertTrue(reading.teach(&usual, ifCurrent: sample))
            XCTAssertFalse(reading.teach(&usual, ifCurrent: other))
        }
        controller.onFinishedTake = { finished in
            XCTAssertTrue(finished.leftOutByLock)
            XCTAssertFalse(finished.isLate)
            XCTAssertEqual(finished.microphone, "A")
            return true
        }
        for i in 1...3 {
            key = "A"
            await capture.setBufferedSamples(sound)
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let end = ContinuousClock.now + .seconds(4)
            while controller.state != .listening, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(3)) }
            XCTAssertEqual(controller.state, .listening)
            controller.stop()
            while controller.hasUnfinishedTakes, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(3)) }
            XCTAssertFalse(controller.hasUnfinishedTakes)
            XCTAssertEqual(usual["A"]?.isProven(for: sample), i == 3)
            XCTAssertNil(usual["B"])
        }
    }

    private actor QuietCapture: AudioCapturing {
        let file = URL.temporaryDirectory.appending(path: "quiet-\(UUID().uuidString).wav")
        let kind: MicrophoneKind, learn: @Sendable () -> Bool
        init(kind: MicrophoneKind, learn: @escaping @Sendable () -> Bool) { (self.kind, self.learn) = (kind, learn) }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 2) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(
                url: file, duration: 2, samples: .init(repeating: 0.2, count: 32_000),
                microphone: TakeMicrophone(kind: kind, sampleRate: 48_000)
            )
            recording.quietThreeMicDirection = ThreeMicQuietDirectionEnroller(learn)
            return recording
        }
        func abortRecording() async {}
    }

    /// Whether a take on three microphones shows them where the person sits.
    @MainActor
    private func teachesDirection(
        _ voice: LeadingEarSource.Voice, on kind: MicrophoneKind = .builtIn
    ) async throws -> Bool {
        let learned = MeasurementBox<Bool>()
        let controller = DictationController(
            capture: QuietCapture(kind: kind) { learned.set(true); return true },
            transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in
                UsualVoice.Reading.current?.record(voice)
                return ASRResult(text: "today is friday", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.takeMicrophone = { "A" }
        controller.voiceSampleDate = { [sample] _ in sample }
        controller.onQuietBuiltInThreeMicTake = { $0.run() }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let end = ContinuousClock.now + .seconds(4)
        while controller.state != .listening, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(3)) }
        controller.stop()
        while controller.hasUnfinishedTakes, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertFalse(controller.hasUnfinishedTakes)
        return learned.get() == true
    }

    @MainActor
    func testOnlyAQuietTakeOfThePersonAloneTeachesTheDirection() async throws {
        let alone = try await teachesDirection(take(0.6))
        XCTAssertTrue(alone)
        let besideSomebody = try await teachesDirection(take(0.6, others: 20))
        XCTAssertFalse(besideSomebody)
        let unlike = try await teachesDirection(take(0.2))
        XCTAssertFalse(unlike)
        let headset = try await teachesDirection(take(0.6), on: .bluetooth)
        XCTAssertFalse(headset)
    }

    func testASampleProvesItselfInAFewTakes() {
        let good = take(0.6)
        XCTAssertFalse(isProven(after: []))
        XCTAssertFalse(isProven(after: [good, good]))
        XCTAssertTrue(isProven(after: [good, good, good]))
        XCTAssertTrue(isProven(after: [good, take(0.3), good]), "one odd take")
        XCTAssertFalse(isProven(after: [good, take(0.3), take(0.3)]), "it fits him badly")
        XCTAssertFalse(isProven(after: .init(repeating: take(0.1), count: 20)), "it doesn't fit him")
        XCTAssertTrue(isProven(after: .init(repeating: take(0.3), count: 20) + .init(repeating: good, count: 5)), "a better microphone")
    }

    // MARK: - How loud the person is

    /// Four numbers a step, and both marks where the person has taught their whisper.
    private func said(
        _ spoken: Float, whispered: Float? = nil, steps: Int = 80, others: Int = 0
    ) -> LeadingEarSource.Voice {
        .init(
            mark: [], lock: (0..<steps).flatMap { [Float($0 < others ? 0.1 : 0.7), spoken, 0, 1] },
            whisperSteps: whispered.map {
                .init(repeating: WhisperMode.Step(spokenLong: spoken, whisperedLong: $0, loudness: 0, isVoiced: true), count: steps)
            } ?? []
        )
    }

    private func sound(_ decibels: Double, steps: Int = 80) -> [Float] {
        .init(repeating: Float(pow(10, decibels / 20)), count: steps * 1_280)
    }

    /// What is known on "desk" after these takes, at the level of the last one.
    private func loudness(after takes: [(LeadingEarSource.Voice, [Float], level: Double?)], isJoined: Bool = false) -> Double? {
        var usual: [String: UsualVoice] = [:]
        for (voice, samples, level) in takes {
            let reading = UsualVoice.Reading(microphone: "desk", sample: sample)
            level.map(reading.inputLevel.set)
            if isJoined { reading.isJoined.set(true) }
            reading.record(voice, of: samples)
            XCTAssertTrue(reading.teach(&usual, ifCurrent: sample))
        }
        XCTAssertNil(usual["desk"]?.loudness(for: other, level: takes.last?.level), "another lesson")
        return usual["desk"]?.loudness(for: sample, level: takes.last?.level)
    }

    /// Its numbers say how like their taught whisper it is, not how like their usual voice.
    func testATakeTheNetworkCallsAWhisperTeachesNothingOfTheUsualVoice() {
        var usual: [String: UsualVoice] = [:]
        for isWhispered in [true, false] {
            let reading = UsualVoice.Reading(microphone: "desk", sample: sample)
            reading.inputLevel.set(-6)
            if isWhispered { reading.heardWhisper.set(true) }
            XCTAssertEqual(reading.isWhispered, isWhispered)
            reading.record(said(0.65), of: sound(-30))
            XCTAssertEqual(reading.teach(&usual, ifCurrent: sample), !isWhispered)
            XCTAssertEqual(reading.isVerifiedSoloOwner, !isWhispered)
        }
    }

    func testFiveSureTakesSayHowLoudThePersonIs() {
        let sure = said(0.65)
        XCTAssertNil(loudness(after: .init(repeating: (sure, sound(-30), -6), count: 4)))
        XCTAssertNil(loudness(after: .init(repeating: (sure, sound(-30), -6), count: 9), isJoined: true), "of several microphones")
        XCTAssertEqual(loudness(after: .init(repeating: (sure, sound(-30), -6), count: 5)) ?? 0, -30, accuracy: 0.01)
        // The middle of them, and of two the softer one.
        let takes = [-20.0, -34, -31, -30, -45, -29].map { (sure, sound($0), Optional(-6.0)) }
        XCTAssertEqual(loudness(after: takes) ?? 0, -31, accuracy: 0.01)
        XCTAssertEqual(loudness(after: .init(repeating: (said(0.65, whispered: 0.3), sound(-30), -6), count: 5)) ?? 0, -30, accuracy: 0.01)
    }

    func testALouderStrangerIsNeverLearnedAsThem() {
        XCTAssertNil(loudness(after: .init(repeating: (said(0.45), sound(-15), -6), count: 9)), "not surely them")
        XCTAssertNil(loudness(after: .init(repeating: (said(0.65, others: 40), sound(-15), -6), count: 9)), "others beside them")
        // A louder stranger between the person's words: only theirs are measured.
        let turn = LeadingEarSource.Voice(mark: [], lock: (0..<80).flatMap { [Float(0.7), $0 < 30 ? 0.65 : 0.2, 0, 1] })
        let sounds = sound(-30, steps: 30) + sound(-15, steps: 50)
        XCTAssertEqual(loudness(after: .init(repeating: (turn, sounds, -6), count: 5)) ?? 0, -30, accuracy: 0.01)
    }

    func testAWhisperNeverCountsAsTheOrdinaryVoice() {
        XCTAssertNil(loudness(after: .init(repeating: (said(0.5), sound(-45), -6), count: 9)))
        XCTAssertNil(loudness(after: .init(repeating: (said(0.61, whispered: 0.7), sound(-45), -6), count: 9)))
    }

    func testShortTakesAndUnknownInputsSayNothing() {
        XCTAssertNil(loudness(after: .init(repeating: (said(0.65, steps: 62), sound(-30, steps: 62), -6), count: 9)))
        XCTAssertNotNil(loudness(after: .init(repeating: (said(0.65, steps: 63), sound(-30, steps: 63), -6), count: 5)))
        XCTAssertNil(loudness(after: .init(repeating: (said(0.65), sound(-30), nil), count: 9)))
        XCTAssertNil(loudness(after: .init(repeating: (said(0.65), [], -6), count: 9)))
    }

    func testAnInputTurnedUpOrDownBeginsAnew() {
        let sure = said(0.65), before = Array(repeating: (sure, sound(-30), Optional(-6.0)), count: 9)
        XCTAssertNil(loudness(after: before + .init(repeating: (sure, sound(-38), -14), count: 4)))
        XCTAssertEqual(loudness(after: before + .init(repeating: (sure, sound(-38), -14), count: 5)) ?? 0, -38, accuracy: 0.01)
        XCTAssertNil(loudness(after: before + [(said(0.3), sound(-38), -14)]), "nor is the old number used at the new level")
    }

    /// Kept before loudness was: it proves the sample as it did, and learns on.
    func testWhatIsKeptAlreadyStaysTrue() throws {
        var usual = UsualVoice(of: sample)
        for _ in 0..<3 { usual.hear(said(0.65), of: sample) }
        let read = try JSONDecoder().decode(UsualVoice.self, from: JSONEncoder().encode(usual))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(usual), as: UTF8.self).contains("loudness"))
        XCTAssertTrue(read.isProven(for: sample))
        XCTAssertNil(read.loudness(for: sample, level: -6))
    }

    /// Takes with somebody else in them and single words say nothing.
    func testOnlyTakesOfThePersonAloneCount() {
        XCTAssertFalse(isProven(after: .init(repeating: take(0.6, others: 20), count: 5)))
        XCTAssertFalse(isProven(after: .init(repeating: take(0.6, steps: 10), count: 5)))
        XCTAssertFalse(isProven(after: .init(repeating: .init(mark: [], lock: []), count: 5)))
    }

    func testAnotherSampleBeginsAnew() throws {
        var usual = UsualVoice(of: sample)
        for _ in 0..<3 { usual.hear(take(0.6), of: sample) }
        XCTAssertFalse(usual.isProven(for: other))
        let kept = try JSONDecoder().decode(UsualVoice.self, from: JSONEncoder().encode(usual))
        XCTAssertTrue(kept.isProven(for: sample), "after a restart, too")
        usual.hear(take(0.6), of: other)
        XCTAssertFalse(usual.isProven(for: other))
        XCTAssertFalse(usual.isProven(for: sample))
    }
}

extension UsualVoiceTests {
    @MainActor
    func testEnglishSuppressionNeedsTheSameMicrophoneAndSampleThroughTheRead() async throws {
        let text = "we left the blue folders beside the printer"
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.25)
        }
        let first = ASRResult(text: text, words: words, audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true)
        let weak = take(0.1, steps: 50)
        enum Change: CaseIterable { case none, microphone, sample, missing, whileReading, switchedBack }
        for change in Change.allCases {
            let mic = MeasurementBox<String>(), date = MeasurementBox<Date>()
            mic.set("A")
            if change != .missing { date.set(sample) }
            let capture = FakeCapture(), paste = FakeInserter()
            await capture.setBufferedSamples(.init(repeating: 0.2, count: 64_000))
            let controller = DictationController(
                capture: capture, transcribe: { _ in first }, transcribeSamples: { _ in first },
                inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
            )
            controller.takeMicrophone = { mic.get() }
            controller.voiceSampleDate = { _ in date.get() }
            controller.secondEar = {
                var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                source.leadingEnglish = LeadingEnglishSource(voice: { _ in weak }, hearAhead: { _, _ in }) { _, _, _ in
                    if change == .whileReading { mic.set("B") }
                    if change == .switchedBack { mic.set("A") }
                    return ""
                }
                return source
            }
            var history = [String]()
            controller.onFinishedTake = { history.append($0.text); return true }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let end = ContinuousClock.now + .seconds(4)
            while controller.state != .listening, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(3)) }
            XCTAssertEqual(controller.state, .listening)
            if change == .microphone || change == .switchedBack { mic.set("B") }
            if change == .sample || change == .missing { date.set(other) }
            controller.stop()
            while controller.hasUnfinishedTakes, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(3)) }
            XCTAssertFalse(controller.hasUnfinishedTakes)
            let expected = change == .none ? "" : TextPipeline().run(text).output.text
            let inserted = await paste.insertedTexts
            XCTAssertEqual(inserted, expected.isEmpty ? [] : [expected], "\(change)")
            XCTAssertEqual(history, [expected], "\(change)")
        }
    }
}
