import DictationCore
import LocalASR
import OpenRambleKit
import SwiftUI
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

    /// A transfer that broke off goes on as another task. Cancel stops that
    /// one, not only the one the download began with.
    func testCancelStopsADownloadThatBrokeOffAndWentOn() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SilentServer.self]
        let downloader = BackgroundModelDownloader()
        let session = URLSession(configuration: configuration, delegate: downloader, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        // Another address, or the download would take this one up as its own.
        let next = session.downloadTask(with: URL(string: "https://huggingface.co/model")!)
        downloader.session = session
        downloader.goOn = { _, _ in next }

        let address = github
        let download = Task { try await downloader.download(from: address, expectedBytes: 10) { _ in } }
        var first: URLSessionTask?
        for _ in 0..<1_000 where first == nil {
            first = await session.allTasks.first { $0.state == .running }
            try await Task.sleep(for: .milliseconds(5))
        }
        let begun = try XCTUnwrap(first)
        let dropped = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost, userInfo: [
            NSURLSessionDownloadTaskResumeData: Data([1]),
        ])
        downloader.urlSession(session, task: begun, didCompleteWithError: dropped)
        XCTAssertEqual(next.state, .running)

        download.cancel()
        for _ in 0..<1_000 where next.state == .running {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotEqual(next.state, .running, "the file still arrives after Cancel")
        // Ends the wait where Cancel did not.
        next.cancel()
        do {
            _ = try await download.value
            XCTFail("a cancelled download has no file")
        } catch {
            XCTAssertEqual(error as? ModelDownloadError, .cancelled)
        }
    }
}

/// Takes every request and never answers.
private final class SilentServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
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
    func testTheAppShipsTheMobileVoiceV51Manifest() throws {
        let manifest = try ModelManifest.bundled()
        XCTAssertEqual(manifest.quantization, "Q4_careful")
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5-Q4_careful.gguf"])
        XCTAssertEqual(ModelSetup.standard().modelName, "OpenRamble Voice v5.1")
        XCTAssertEqual(ModelSetup.standard().byteCount, 489487844)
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

    func testADayHeadingStartsWithACapitalInEveryLanguage() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = Date(timeIntervalSince1970: 1_699_963_200)
        func title(_ language: String, now: TimeInterval) -> String {
            TakeList.title(for: day, calendar: calendar, now: day.addingTimeInterval(now), locale: Locale(identifier: language))
        }
        XCTAssertEqual(title("ru_RU", now: 864_000).first, "В", "вторник is written small inside a sentence")
        XCTAssertEqual(title("fr_FR", now: 864_000).first, "M")
        XCTAssertEqual(title("en_US", now: 864_000), "Tuesday, November 14")
        XCTAssertEqual(
            TakeList.title(for: day, shortWeekday: true, calendar: calendar, now: day.addingTimeInterval(864_000), locale: Locale(identifier: "en_US")),
            "Tue, November 14", "where the long weekday does not fit on the line")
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
            files: [.init(path: "model.gguf", byteCount: 10, sha256: String(repeating: "a", count: 64))]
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
            files: [.init(path: "model.gguf", byteCount: 10, sha256: String(repeating: "a", count: 64))]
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
    @MainActor
    func testTheSpaceLeftOnThePhoneFitsInTheDownloadError() {
        let message = ModelSetup.describe(.notEnoughDiskSpace(requiredBytes: 587_385_412, availableBytes: 200_000_000))
        let room = CGSize(width: 375 - 2 * 20, height: 1000)
        @MainActor
        func height(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.environment(\.dynamicTypeSize, .accessibility3))
                .sizeThatFits(in: room).height
        }
        let text = Text(message).typeset(Bauspiel.Typography.meta).multilineTextAlignment(.center)
        let full = height(text.fixedSize(horizontal: false, vertical: true))
        XCTAssertGreaterThan(full, height(text.lineLimit(2)))
        XCTAssertEqual(height(IOSOnboardingFlowView.downloadMessage(message, isError: true)), full, accuracy: 1)
    }

    private typealias Conditions = IOSOnboardingConditions

    func testWalkthroughRunsOnlyForFreshInstallsWithNoTakes() {
        XCTAssertTrue(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 0))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 0))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: false, existingTakeCount: 1))
        XCTAssertFalse(IOSOnboardingPolicy.shouldShowWalkthrough(completed: true, existingTakeCount: 5))
    }

    func testThreeStepOrderAndSavedStepRestoration() {
        XCTAssertEqual(IOSOnboardingStep.allCases, [.welcome, .yourVoice, .tryIt])
        XCTAssertFalse(IOSOnboardingStep.welcome.hasPrevious)
        XCTAssertEqual(IOSOnboardingStep.welcome.next, .yourVoice)
        XCTAssertEqual(IOSOnboardingStep.yourVoice.next, .tryIt)
        XCTAssertEqual(IOSOnboardingStep.tryIt.previous, .yourVoice)
        XCTAssertTrue(IOSOnboardingStep.tryIt.isLast)
        XCTAssertEqual(IOSOnboardingStep.welcome.progressAccessibilityLabel, "Step 1 of 3")
        XCTAssertEqual(IOSOnboardingStep.yourVoice.progressText, "2 of 3")
        XCTAssertEqual(IOSOnboardingStep.tryIt.progressAccessibilityLabel, "Step 3 of 3")

        XCTAssertEqual(IOSOnboardingStep.restored(savedRawValue: nil), .welcome)
        XCTAssertEqual(IOSOnboardingStep.restored(savedRawValue: IOSOnboardingStep.yourVoice.rawValue), .yourVoice)
        XCTAssertEqual(IOSOnboardingStep.restored(savedRawValue: IOSOnboardingStep.tryIt.rawValue), .tryIt)
        XCTAssertEqual(IOSOnboardingStep.restored(savedRawValue: 99), .welcome)
    }

    func testNavigationBlocksOnlyWhileRecording() {
        for step in IOSOnboardingStep.allCases {
            XCTAssertNil(IOSOnboardingGate.blockReason(step: step, conditions: Conditions()))
            XCTAssertNotNil(IOSOnboardingGate.blockReason(step: step, conditions: Conditions(isRecording: true)))
        }
    }

    func testRestoredSetupAlwaysOffersOneWayToRestartAnInterruptedDownload() {
        for step in IOSOnboardingStep.allCases {
            let restored = IOSOnboardingStep.restored(savedRawValue: step.rawValue)
            for model in [IOSModelProgress.absent, .failed, .downloading, .verifying, .ready] {
                let actions = [restored.downloadsOnContinue(model: model), restored.showsDownloadRecovery(model: model)]
                XCTAssertEqual(actions.filter { $0 }.count, model == .absent || model == .failed ? 1 : 0,
                               "\(restored) with \(model)")
            }
        }
    }

    func testWelcomeStartsTheDownloadAndSaysItsSize() {
        XCTAssertEqual(IOSOnboardingStep.welcome.primaryTitle(model: .absent, downloadSize: "500 MB"), "Get started")
        XCTAssertEqual(IOSOnboardingStep.welcome.primaryTitle(model: .ready, downloadSize: "500 MB"), "Get started")
        XCTAssertTrue(IOSOnboardingStep.welcome.downloadsOnContinue(model: .absent))
        XCTAssertTrue(IOSOnboardingStep.welcome.downloadsOnContinue(model: .failed))
        XCTAssertFalse(IOSOnboardingStep.welcome.downloadsOnContinue(model: .downloading))
        XCTAssertEqual(
            IOSOnboardingStep.welcome.costNote(model: .absent, downloadSize: "500 MB"),
            "One 500 MB download. No account."
        )
        XCTAssertNil(IOSOnboardingStep.welcome.costNote(model: .ready, downloadSize: "500 MB"))
        XCTAssertEqual(IOSOnboardingStep.tryIt.primaryTitle(model: .ready, downloadSize: ""), "Done")
    }

    func testGuideListsNoisyRoomsFirst() {
        XCTAssertEqual(IOSFeatureGuideTopic.allCases.first, .noisyRooms)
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

final class WriterLanguageTests: XCTestCase {
    func testOnlyThePersonsOwnTakesUseThePhonesLanguages() {
        XCTAssertFalse(Writer.usesPersonLanguages(isDictation: false, fromKeyboard: false), "an opened or shared file")
        XCTAssertTrue(Writer.usesPersonLanguages(isDictation: true, fromKeyboard: false), "a dictation written again")
        XCTAssertTrue(Writer.usesPersonLanguages(isDictation: false, fromKeyboard: true), "the keyboard's file retry")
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

final class PolishNamesTests: XCTestCase {
    /// The Mac writes these names right without being taught. The iPhone gave
    /// the same take back in Cyrillic, or as the ordinary word it sounds like.
    func testNamesTheMacKnowsAreWrittenOnTheIPhoneToo() {
        let polish = Polish()
        XCTAssertEqual(polish("Кубернетис и докер стоят на сервере."), "Kubernetes и Docker стоят на сервере.")
        XCTAssertTrue(polish("I asked cloud code to fix the failing pull request.").contains("Claude Code"))
    }

    func testOrdinaryWordsAreLeftAlone() {
        let polish = Polish()
        for said in ["The queen walked past the cloud.", "Мы встретились в центре города.", "The first test flight lasted nine minutes."] {
            XCTAssertEqual(polish(said), said)
        }
    }

    func testThePersonsOwnSpellingWinsAndOnlyTheirWordsReachTheEngine() {
        let polish = Polish(replacements: [DictionaryReplacement(spoken: "докер", written: "ДОКЕР")])
        XCTAssertTrue(polish("докер стоит на сервере").hasPrefix("ДОКЕР"))
        XCTAssertEqual(polish.vocabulary, ["ДОКЕР"])
        XCTAssertEqual(polish, Polish(replacements: polish.replacements))
    }
}
