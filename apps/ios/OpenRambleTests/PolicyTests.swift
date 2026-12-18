import DictationCore
import LocalASR
import OpenRambleKit
import UIKit
import XCTest
@testable import OpenRamble

final class ModelDownloadTests: XCTestCase {
    private let policy = ModelDownloadPolicy()
    private let github = URL(string: "https://release-assets.githubusercontent.com/model")!

    func testAWholeFileFromAnApprovedHostPasses() {
        XCTAssertNil(BackgroundModelDownloader.check(
            status: 200, finalURL: github, expectedBytes: 10, actualBytes: 10, policy: policy))
    }

    func testAnErrorPageIsNotAModel() {
        XCTAssertEqual(BackgroundModelDownloader.check(
            status: 404, finalURL: github, expectedBytes: 10, actualBytes: 10, policy: policy), .httpStatus(404))
    }

    func testARedirectOffTheAllowlistIsRefused() {
        // A background transfer follows redirects itself; the host it ended on is checked.
        let elsewhere = URL(string: "https://example.com/model")!
        XCTAssertEqual(BackgroundModelDownloader.check(
            status: 200, finalURL: elsewhere, expectedBytes: 10, actualBytes: 10, policy: policy),
            .unapprovedURL("example.com"))
    }

    func testAFileOfTheWrongSizeIsRefused() {
        XCTAssertEqual(BackgroundModelDownloader.check(
            status: 200, finalURL: github, expectedBytes: 10, actualBytes: 9, policy: policy),
            .unexpectedSize(expected: 10, actual: 9))
    }

    func testAFullDiskIsNotANetworkProblem() {
        XCTAssertTrue(BackgroundModelDownloader.isLocalWriteFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
        XCTAssertFalse(BackgroundModelDownloader.isLocalWriteFailure(URLError(.networkConnectionLost)))
    }
}

final class ModelSetupTests: XCTestCase {
    @MainActor
    func testStoreStatesReadAsThePersonSeesThem() {
        XCTAssertEqual(ModelSetup.phase(for: .notInstalled), .absent)
        XCTAssertEqual(ModelSetup.phase(for: .repairRequired("x")), .absent, "an interrupted install is fixed by downloading again")
        XCTAssertEqual(ModelSetup.phase(for: .failed(.cancelled)), .absent, "cancelling is not a failure")
        XCTAssertEqual(ModelSetup.phase(for: .downloading(receivedBytes: 1, totalBytes: 2)), .downloading(received: 1, total: 2))
        guard case .failed(let message, _) = ModelSetup.phase(for: .failed(.notEnoughDiskSpace(requiredBytes: 2_000_000_000, availableBytes: 1_000_000_000))) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(message.contains("free space"), message)
    }

    @MainActor
    func testAStoppedDownloadSpeaksInTheAppsWordsAndKeepsTheSystemsAside() {
        let reason = "parakeet-ultra-Q4_K_M.gguf: The Internet connection appears to be offline. (NSURLErrorDomain -1009)"
        guard case let .failed(message, detail) = ModelSetup.phase(for: .failed(.download(reason))) else {
            return XCTFail("expected a failure")
        }
        XCTAssertEqual(message, "The download stopped. Try again when you’re online.")
        XCTAssertEqual(detail, reason, "the system's words are kept, aside")
    }

    @MainActor
    func testTheAppShipsTheManifestTheMacShips() throws {
        let manifest = try ModelManifest.bundled()
        XCTAssertEqual(manifest.quantization, "Q4_K_M")
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v4-Q4_K_M.gguf"])
        XCTAssertEqual(ModelSetup.standard().modelName, "OpenRamble Voice v4")
        XCTAssertEqual(ModelSetup.standard().byteCount, 486_280_128)
    }
}

@MainActor
final class ClipboardTests: XCTestCase {
    func testWordsGoToTheClipboard() {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        Clipboard.copy("Hello there.", to: pasteboard)
        XCTAssertEqual(pasteboard.string, "Hello there.")
    }
}

final class LayoutTests: XCTestCase {
    func testTakesAreGroupedByDayInOrder() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let monday = Date(timeIntervalSince1970: 1_700_000_000)
        let takes = [
            Take(recordedAt: monday, duration: 1),
            Take(recordedAt: monday.addingTimeInterval(60), duration: 1),
            Take(recordedAt: monday.addingTimeInterval(86_400), duration: 1),
        ]
        let days = TakeList.days(takes, calendar: calendar)
        XCTAssertEqual(days.map(\.takes.count), [2, 1])
    }

    func testLevelsFillTheRangeOfSpeech() {
        XCTAssertEqual(AudioSink.normalized(decibels: -160), 0)
        XCTAssertEqual(AudioSink.normalized(decibels: 0), 1)
        XCTAssertEqual(AudioSink.normalized(decibels: -25), 0.5, accuracy: 0.001)
        // A quiet microphone's voice, raised as the pause rule raises it,
        // builds the same skyline as the app's.
        XCTAssertEqual(AudioSink.lifted(0.1, by: 10), 0.5, accuracy: 0.001, "ten times is twenty decibels")
        XCTAssertEqual(AudioSink.lifted(0.9, by: 10), 1)
        XCTAssertEqual(AudioSink.lifted(0.3, by: 1), 0.3)
        XCTAssertEqual(AudioSink.lifted(0, by: 10), 0, "nothing heard stays nothing")
        XCTAssertEqual(AudioSink.normalized(decibels: -.infinity), 0)
    }

    @MainActor
    func testWritingLineFormatsProgress() {
        XCTAssertEqual(WritingLine.label(for: nil), "Writing", "a state has no ellipsis")
        XCTAssertEqual(WritingLine.label(for: 0), "Writing")
        XCTAssertEqual(WritingLine.label(for: 0.004), "Writing · 1%")
        XCTAssertEqual(WritingLine.label(for: 0.426), "Writing · 42%")
        XCTAssertEqual(WritingLine.label(for: 1.0), "Writing · 99%")
    }
}

/// Records what the store asked for and refuses, so nothing is fetched.
final class RecordingDownloader: ModelDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var requested: [URL] { lock.withLock { urls } }

    func download(from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        lock.withLock { urls.append(url) }
        throw ModelDownloadError.cancelled
    }
}

final class ModelResumeTests: XCTestCase {
    private func setup(pending: Bool) throws -> (ModelSetup, RecordingDownloader, URL) {
        let root = URL.temporaryDirectory.appending(path: "models-\(UUID().uuidString)", directoryHint: .isDirectory)
        let manifest = ModelManifest(
            modelID: "test-model", repository: "handy-computer/test-model", revision: "abc",
            runtimeVersion: "test", quantization: "Q4_K_M", license: "MIT",
            files: [.init(path: "model.gguf", byteCount: 10, sha256: String(repeating: "0", count: 64))]
        )
        let downloader = RecordingDownloader()
        let store = ModelStore(
            manifest: manifest, layout: try ModelInstallLayout(manifest: manifest, root: root),
            downloader: downloader, retryDelay: .zero
        )
        return (MainActor.assumeIsolated {
            ModelSetup(store: store, byteCount: 10, pendingDownload: { pending })
        }, downloader, root)
    }

    @MainActor
    func testADownloadStartedBeforeTheAppEndedIsCarriedOn() async throws {
        let (setup, downloader, root) = try setup(pending: true)
        defer { try? FileManager.default.removeItem(at: root) }
        setup.start { _ in }
        for _ in 0..<100 where downloader.requested.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(downloader.requested.isEmpty, "the install the person started goes on by itself")
    }

    @MainActor
    func testRemovingTheModelAlsoRemovesACopyWaitingToBeInstalled() async throws {
        let root = URL.temporaryDirectory.appending(path: "models-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = ModelManifest(
            modelID: "test-model", repository: "handy-computer/test-model", revision: "abc",
            runtimeVersion: "test", quantization: "Q4_K_M", license: "MIT",
            files: [.init(path: "model.gguf", byteCount: 10, sha256: String(repeating: "0", count: 64))]
        )
        let store = ModelStore(
            manifest: manifest, layout: try ModelInstallLayout(manifest: manifest, root: root),
            downloader: RecordingDownloader(), retryDelay: .zero
        )
        let discarded = Counter()
        let setup = ModelSetup(store: store, byteCount: 10, discardArrived: { await discarded.add() })

        await setup.remove()

        let count = await discarded.value
        XCTAssertEqual(count, 1, "a removed model leaves no hidden copy behind to fill the disk or come back")
    }

    @MainActor
    func testNothingIsDownloadedUnasked() async throws {
        let (setup, downloader, root) = try setup(pending: false)
        defer { try? FileManager.default.removeItem(at: root) }
        setup.start { _ in }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(downloader.requested.isEmpty, "the model is fetched only when the person asks")
        XCTAssertEqual(setup.phase, .absent)
    }
}

actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}

final class IOSOnboardingTests: XCTestCase {
    private typealias Conditions = IOSOnboardingConditions

    func testWalkthroughRunsOnlyForFreshInstallsWithNoTakes() {
        XCTAssertTrue(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 0))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 0))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 1))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 5))
    }

    /// iOS ends the app when Full Access changes; the person, back from
    /// Settings with a take already made, still finishes the walkthrough.
    func testTheWalkthroughComesBackAfterIOSEndsTheAppForFullAccess() {
        XCTAssertTrue(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 1, waitsOnKeyboard: true))
        XCTAssertTrue(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 5, waitsOnKeyboard: true))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 1, waitsOnKeyboard: false))
    }

    func testTheStepsFollowTheMacWithTheKeyboardAfterTheFirstTake() {
        XCTAssertEqual(IOSOnboardingStep.allCases, [.welcome, .setup, .tryIt, .keyboard, .tour, .ready])
        XCTAssertFalse(IOSOnboardingStep.welcome.hasPrevious)
        XCTAssertEqual(IOSOnboardingStep.tryIt.next, .keyboard)
        XCTAssertEqual(IOSOnboardingStep.keyboard.previous, .tryIt)
        XCTAssertTrue(IOSOnboardingStep.ready.isLast)
        XCTAssertEqual(IOSOnboardingStep.welcome.progressAccessibilityLabel, "Step 1 of 6")
        XCTAssertEqual(IOSOnboardingStep.ready.progressAccessibilityLabel, "Step 6 of 6")
    }

    /// One question at a time: the microphone, then the voice model, which has
    /// been downloading underneath since the first screen.
    func testSetupAsksOneThingAtATimeInOrderOfNeed() {
        var conditions = Conditions(microphone: .undetermined, model: .downloading)
        XCTAssertEqual(IOSOnboardingSetupTask.current(conditions), .microphone)
        XCTAssertEqual(IOSOnboardingSetupAction.current(conditions), .askMicrophone)
        conditions.microphone = .denied
        XCTAssertEqual(IOSOnboardingSetupAction.current(conditions), .openSettings)
        conditions.microphone = .granted
        XCTAssertEqual(IOSOnboardingSetupTask.current(conditions), .voice)
        XCTAssertEqual(IOSOnboardingSetupAction.current(conditions), .wait)
        conditions.model = .failed
        XCTAssertEqual(IOSOnboardingSetupAction.current(conditions), .retryDownload)
        conditions.model = .absent
        XCTAssertEqual(IOSOnboardingSetupAction.current(conditions), .download)
        conditions.model = .ready
        XCTAssertNil(IOSOnboardingSetupTask.current(conditions))
        XCTAssertEqual(IOSOnboardingSetupAction.current(conditions), .next)
    }

    /// The button that asks for the microphone says "Continue": the person
    /// answers iOS's own question, not one of ours that looks like it.
    func testTheMicrophoneButtonNeverSaysAllow() {
        XCTAssertEqual(IOSOnboardingSetupAction.askMicrophone.title(downloadSize: "1 GB"), "Continue")
        XCTAssertEqual(IOSOnboardingSetupAction.openSettings.title(downloadSize: "1 GB"), "Open Settings")
        XCTAssertEqual(IOSOnboardingSetupAction.download.title(downloadSize: "1 GB"), "Download · 1 GB")
    }

    /// A dead button always says why, underneath it.
    func testTheButtonIsDeadOnlyWithAReason() {
        let ready = Conditions(microphone: .granted, model: .ready)
        XCTAssertNil(IOSOnboardingGate.blockReason(step: .welcome, conditions: Conditions()))
        XCTAssertNotNil(IOSOnboardingGate.blockReason(step: .tour, conditions: Conditions(isRecording: true)))
        XCTAssertEqual(
            IOSOnboardingGate.blockReason(step: .setup, conditions: Conditions(microphone: .granted, model: .downloading)),
            "The voice model is still downloading."
        )
        XCTAssertNil(IOSOnboardingGate.blockReason(step: .setup, conditions: Conditions(microphone: .granted, model: .failed)))
        XCTAssertNotNil(IOSOnboardingGate.blockReason(step: .tryIt, conditions: ready))
        var tried = ready
        tried.trialDone = true
        XCTAssertNil(IOSOnboardingGate.blockReason(step: .tryIt, conditions: tried))
        // The keyboard's own button opens Settings; skipping is always there.
        XCTAssertNil(IOSOnboardingGate.blockReason(step: .keyboard, conditions: tried))
    }

    /// A replay is a tour, not a test: nothing waits for a download or a take.
    func testAReplayStepsFreely() {
        let replay = Conditions(microphone: .granted, model: .downloading, isReplay: true)
        XCTAssertNil(IOSOnboardingGate.blockReason(step: .setup, conditions: replay))
        XCTAssertEqual(IOSOnboardingSetupAction.current(replay), .next)
        XCTAssertNil(IOSOnboardingGate.blockReason(step: .tryIt, conditions: replay))
        XCTAssertFalse(IOSOnboardingPolicy.advancesBySelf(step: .setup, conditions: Conditions(microphone: .granted, model: .ready, isReplay: true)))
        XCTAssertTrue(IOSOnboardingPolicy.advancesBySelf(step: .setup, conditions: Conditions(microphone: .granted, model: .ready)))
        XCTAssertFalse(IOSOnboardingPolicy.advancesBySelf(step: .setup, conditions: Conditions(microphone: .granted, model: .downloading)))
    }

    func testSkipIsOfferedWhereThePrimaryButtonDoesNotMoveOn() {
        let ready = Conditions(microphone: .granted, model: .ready)
        XCTAssertTrue(IOSOnboardingPolicy.offersSkip(step: .tryIt, conditions: ready))
        XCTAssertTrue(IOSOnboardingPolicy.offersSkip(step: .keyboard, conditions: ready))
        XCTAssertFalse(IOSOnboardingPolicy.offersSkip(step: .tour, conditions: ready))
        var done = ready
        done.trialDone = true
        done.keyboardReady = true
        XCTAssertFalse(IOSOnboardingPolicy.offersSkip(step: .tryIt, conditions: done))
        XCTAssertFalse(IOSOnboardingPolicy.offersSkip(step: .keyboard, conditions: done))
        XCTAssertTrue(IOSOnboardingPolicy.offersSkip(step: .setup, conditions: Conditions(microphone: .denied, model: .ready)))
    }

    /// The first button starts the download and says what it costs.
    func testWelcomeStartsTheDownloadAndSaysItsSize() {
        XCTAssertEqual(IOSOnboardingStep.welcome.primaryTitle(model: .absent, downloadSize: "1.2 GB"), "Download · 1.2 GB")
        XCTAssertEqual(IOSOnboardingStep.welcome.primaryTitle(model: .ready, downloadSize: "1.2 GB"), "Get started")
        XCTAssertTrue(IOSOnboardingStep.welcome.downloadsOnContinue(model: .absent))
        XCTAssertTrue(IOSOnboardingStep.welcome.downloadsOnContinue(model: .failed))
        XCTAssertFalse(IOSOnboardingStep.welcome.downloadsOnContinue(model: .downloading))
        XCTAssertNotNil(IOSOnboardingStep.welcome.costNote(model: .absent))
        XCTAssertNil(IOSOnboardingStep.welcome.costNote(model: .ready))
        XCTAssertEqual(IOSOnboardingStep.ready.primaryTitle(model: .ready, downloadSize: ""), "Done")
    }

    /// Clean-up exists for English and Russian speech. Hebrew is not heard on
    /// the iPhone at all, so its demo is English speech, which is.
    func testTheDemoPromisesOnlyWhatTheIPhoneDoes() {
        XCTAssertTrue(IOSOnboardingDemo.cleansUp(.english))
        XCTAssertTrue(IOSOnboardingDemo.cleansUp(.russian))
        XCTAssertFalse(IOSOnboardingDemo.cleansUp(.german))
        XCTAssertFalse(IOSOnboardingDemo.cleansUp(.hebrew))
        XCTAssertEqual(IOSOnboardingDemo.spoken(language: .hebrew), "can we meet on wednesday at three")
        XCTAssertEqual(IOSOnboardingDemo.typed(language: .hebrew), "Can we meet on Wednesday at three?")
        XCTAssertEqual(IOSOnboardingDemo.spoken(language: .english), "Um, let’s meet Tuesday. Scratch that. Let’s meet Wednesday.")
        XCTAssertEqual(IOSOnboardingDemo.typed(language: .english), "Let’s meet Wednesday.")
    }

    func testTheTourShowsEveryAbilityOnceAndNeverHebrewSpeech() {
        let topics = IOSOnboardingTourTopic.allCases
        XCTAssertEqual(Set(topics.map(\.title)).count, topics.count)
        for topic in topics {
            XCTAssertFalse(topic.title.isEmpty)
            XCTAssertFalse(topic.detail.isEmpty)
            XCTAssertFalse(topic.detail.localizedCaseInsensitiveContains("Hebrew"))
        }
    }

    func testTheKeyboardMarksThatItArrivedWithFullAccess() throws {
        let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }
        XCTAssertFalse(KeyboardBridge.hasKeyboardArrived(container: container))
        KeyboardBridge.noteKeyboardArrived(container: container)
        XCTAssertTrue(KeyboardBridge.hasKeyboardArrived(container: container))
    }
}

final class MobileComputePolicyTests: XCTestCase {
    func testCPUThreadLimitStepsDownForLowPowerAndHighThermals() {
        XCTAssertEqual(MobileComputePolicy.cpuThreadLimit(lowPowerMode: false, thermalState: .nominal), 0)
        XCTAssertEqual(MobileComputePolicy.cpuThreadLimit(lowPowerMode: false, thermalState: .fair), 0)
        XCTAssertEqual(MobileComputePolicy.cpuThreadLimit(lowPowerMode: false, thermalState: .serious), 1)
        XCTAssertEqual(MobileComputePolicy.cpuThreadLimit(lowPowerMode: false, thermalState: .critical), 1)
        XCTAssertEqual(MobileComputePolicy.cpuThreadLimit(lowPowerMode: true, thermalState: .nominal), 1)
        XCTAssertEqual(MobileComputePolicy.cpuThreadLimit(lowPowerMode: true, thermalState: .fair), 1)
    }

    @MainActor
    func testDictationForwardsLifecycleGPUToggleTrimAndComputePolicy() async throws {
        let rig = await Rig()
        defer { rig.clean() }

        rig.dictation.handleApplicationState(active: true)
        rig.dictation.handleApplicationState(active: false)
        rig.dictation.handleBackgrounded()
        rig.dictation.handleMemoryWarning()
        rig.dictation.applyComputePolicy(lowPowerMode: true, thermalState: .nominal)
        rig.dictation.applyComputePolicy(lowPowerMode: false, thermalState: .nominal)

        // Wait briefly for detached MainActor tasks to reach the actor double.
        for _ in 0..<50 {
            let trims = await rig.engine.trimCount
            let limits = await rig.engine.cpuThreadLimits
            let gpus = await rig.engine.gpuStates
            if trims >= 2, limits.count >= 2, gpus.count >= 3 { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        let gpuStates = await rig.engine.gpuStates
        let trimCount = await rig.engine.trimCount
        let cpuThreadLimits = await rig.engine.cpuThreadLimits

        XCTAssertEqual(gpuStates.count, 3)
        XCTAssertTrue(gpuStates.contains(true))
        XCTAssertEqual(gpuStates.filter { !$0 }.count, 2)
        XCTAssertEqual(trimCount, 2, "backgrounding and memory warning must both trim scratch")
        XCTAssertTrue(rig.dictation.isModelOpen, "trimming must keep the mapped model open")
        XCTAssertEqual(Set(cpuThreadLimits), [0, 1])
    }
}
