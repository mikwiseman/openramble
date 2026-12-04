import LocalASR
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
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v3-Q4_K_M.gguf"])
        XCTAssertEqual(ModelSetup.standard().modelName, "OpenRamble Voice v3")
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
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: -160), 0)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: 0), 1)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: -25), 0.5, accuracy: 0.001)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: -.infinity), 0)
    }

    @MainActor
    func testWritingLineFormatsProgress() {
        XCTAssertEqual(WritingLine.label(for: nil), "writing", "a state has no ellipsis")
        XCTAssertEqual(WritingLine.label(for: 0), "writing")
        XCTAssertEqual(WritingLine.label(for: 0.004), "writing · 1%")
        XCTAssertEqual(WritingLine.label(for: 0.426), "writing · 42%")
        XCTAssertEqual(WritingLine.label(for: 1.0), "writing · 99%")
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
    func testWalkthroughRunsOnlyForFreshInstallsWithNoTakes() {
        XCTAssertTrue(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 0))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 0))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 1))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 5))
    }

    func testOnboardingStepsAdvanceAndReturnSymmetrically() {
        XCTAssertEqual(IOSOnboardingStep.allCases, [.tryIt, .everywhere, .guide])
        XCTAssertFalse(IOSOnboardingStep.tryIt.hasPrevious)
        XCTAssertEqual(IOSOnboardingStep.tryIt.next, .everywhere)
        XCTAssertEqual(IOSOnboardingStep.everywhere.previous, .tryIt)
        XCTAssertEqual(IOSOnboardingStep.everywhere.next, .guide)
        XCTAssertTrue(IOSOnboardingStep.guide.isLast)
        XCTAssertEqual(IOSOnboardingStep.tryIt.primaryButtonTitle, "continue")
        XCTAssertEqual(IOSOnboardingStep.guide.primaryButtonTitle, "start")
        XCTAssertEqual(IOSOnboardingStep.tryIt.progressAccessibilityLabel, "Step 1 of 3")
        XCTAssertEqual(IOSOnboardingStep.guide.progressAccessibilityLabel, "Step 3 of 3")
    }

    func testPromptsAndGuideTopicsProvideCompleteCopy() {
        XCTAssertEqual(IOSTryOutPrompt.allCases.count, 2)
        for prompt in IOSTryOutPrompt.allCases {
            XCTAssertFalse(prompt.title.isEmpty)
            XCTAssertFalse(prompt.phrase.isEmpty)
            XCTAssertFalse(prompt.note.isEmpty)
        }
        XCTAssertEqual(IOSFeatureGuideTopic.allCases.count, 5)
        for topic in IOSFeatureGuideTopic.allCases {
            XCTAssertFalse(topic.title.isEmpty)
        }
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
