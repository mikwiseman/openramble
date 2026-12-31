import LocalASR
import XCTest

/// Combines the speech model and companion speaker identification bundle into one Voice progress bar.
final class ModelPairStateTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/tmp/engine")

    private func combined(_ main: ModelState, _ speaker: ModelState) -> ModelState {
        ModelPairState.combine(
            main: main,
            speaker: speaker,
            mainTotalBytes: 486,
            speakerTotalBytes: 14,
            mainFileCount: 1,
            speakerFileCount: 10
        )
    }

    func testBothReadyProducesReady() {
        let state = combined(.ready(directory: directory), .ready(directory: URL(fileURLWithPath: "/tmp/speaker")))
        XCTAssertEqual(state, .ready(directory: directory))
    }

    func testReadySpeechWithoutSpeakerKeepsDictationReady() {
        let state = combined(.ready(directory: directory), .notInstalled)
        XCTAssertEqual(state, .ready(directory: directory))
    }

    func testFreshDownloadAddsMissingSpeakerBytesToTotal() {
        let state = combined(.downloading(receivedBytes: 50, totalBytes: 486), .notInstalled)
        XCTAssertEqual(state, .downloading(receivedBytes: 50, totalBytes: 500))
    }

    func testDownloadContinuesSmoothlyFromSpeechIntoSpeakerBundle() {
        let state = combined(
            .ready(directory: directory),
            .downloading(receivedBytes: 6, totalBytes: 14)
        )
        XCTAssertEqual(state, .downloading(receivedBytes: 492, totalBytes: 500))
    }

    func testSpeakerFirstDownloadReportsCombinedProgress() {
        let downloadingSpeaker = combined(
            .notInstalled,
            .downloading(receivedBytes: 7, totalBytes: 14)
        )
        XCTAssertEqual(downloadingSpeaker, .downloading(receivedBytes: 7, totalBytes: 500))

        let verifyingSpeaker = combined(
            .notInstalled,
            .verifying(checked: 5, total: 10)
        )
        XCTAssertEqual(verifyingSpeaker, .downloading(receivedBytes: 14, totalBytes: 500))
    }

    func testVerifyingAddsFileCountsAcrossBothModels() {
        let state = combined(.verifying(checked: 1, total: 1), .notInstalled)
        XCTAssertEqual(state, .verifying(checked: 1, total: 11))
    }

    func testVerifyingSpeakerContinuesFromSpeechFileCount() {
        let state = combined(.ready(directory: directory), .verifying(checked: 3, total: 10))
        XCTAssertEqual(state, .verifying(checked: 4, total: 11))
    }

    func testSpeechFailureSurfacesDirectlyWhileSpeakerFailureLeavesDictationReady() {
        let failure = ModelStoreError.download("broken")
        XCTAssertEqual(combined(.failed(failure), .notInstalled), .failed(failure))
        XCTAssertEqual(combined(.ready(directory: directory), .failed(failure)), .ready(directory: directory))
        XCTAssertEqual(combined(.ready(directory: directory), .repairRequired("checksum")), .ready(directory: directory))
    }

    func testDeletingEitherModelShowsDeleting() {
        XCTAssertEqual(combined(.deleting, .ready(directory: directory)), .deleting)
        XCTAssertEqual(combined(.ready(directory: directory), .deleting), .deleting)
    }

    func testRemainingBytesAccountsForUnifiedAndPartialInstalls() {
        XCTAssertEqual(
            ModelPairState.remainingBytes(
                main: .notInstalled,
                speaker: .notInstalled,
                mainTotalBytes: 486,
                speakerTotalBytes: 14,
                engineRejectedMainModel: false
            ),
            500
        )
        XCTAssertEqual(
            ModelPairState.remainingBytes(
                main: .ready(directory: directory),
                speaker: .notInstalled,
                mainTotalBytes: 486,
                speakerTotalBytes: 14,
                engineRejectedMainModel: false
            ),
            14
        )
        XCTAssertEqual(
            ModelPairState.remainingBytes(
                main: .ready(directory: directory),
                speaker: .repairRequired("x"),
                mainTotalBytes: 486,
                speakerTotalBytes: 14,
                engineRejectedMainModel: false
            ),
            14
        )
        XCTAssertEqual(
            ModelPairState.remainingBytes(
                main: .ready(directory: directory),
                speaker: .ready(directory: directory),
                mainTotalBytes: 486,
                speakerTotalBytes: 14,
                engineRejectedMainModel: true
            ),
            486
        )
    }

    func testFailedSpeakerDownloadDoesNotAddOffsetToCombinedProgress() {
        let offline = ModelStoreError.download("offline")
        XCTAssertEqual(
            ModelPairState.completedSpeakerOffset(
                neededSpeaker: true,
                speakerState: .failed(offline),
                speakerTotalBytes: 14
            ),
            0
        )
        XCTAssertEqual(
            ModelPairState.completedSpeakerOffset(
                neededSpeaker: true,
                speakerState: .ready(directory: directory),
                speakerTotalBytes: 14
            ),
            14
        )
        XCTAssertEqual(
            ModelPairState.completedSpeakerOffset(
                neededSpeaker: false,
                speakerState: .ready(directory: directory),
                speakerTotalBytes: 14
            ),
            0
        )
    }
}
