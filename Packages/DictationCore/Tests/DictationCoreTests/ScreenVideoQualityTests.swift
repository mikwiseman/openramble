import Foundation
import XCTest
@testable import DictationCore

final class ScreenVideoQualityTests: XCTestCase {
    func testOlderSettingsKeepTheirCameraAndStartWithSmallVideo() throws {
        let old = Data(#"{"displayID":42,"cameraEnabled":true,"bubbleScale":0.3}"#.utf8)
        var options = try JSONDecoder().decode(ScreenRecordingOptions.self, from: old)
        XCTAssertEqual(options.videoQuality, .small)
        XCTAssertEqual(options, ScreenRecordingOptions(displayID: 42, cameraEnabled: true, bubbleScale: 0.3))
        options.videoQuality = .best
        let saved = try JSONEncoder().encode(options)
        XCTAssertEqual(try JSONDecoder().decode(ScreenRecordingOptions.self, from: saved), options)
    }

    func testDefaultKeepsTheMovieWithinTheHourlyBudgetAt1080p() {
        let settings = ScreenRecordingOptions().videoQuality.settings(width: 1920, height: 1080)
        XCTAssertEqual(settings.framesPerSecond, 15)
        XCTAssertEqual(settings.keyFrameSeconds, 4)
        let total = settings.bitsPerSecond + settings.audioBitsPerSecond
        XCTAssertTrue((150...300).contains(total * 3600 / 8_000_000))
        let large = ScreenVideoQuality.small.settings(width: 3840, height: 2160)
        XCTAssertEqual(large.bitsPerSecond, settings.bitsPerSecond * 2)
    }

    func testVideoBudgetsIncreaseWithQualityAndAllowForBiggerScreens() {
        let choices = ScreenVideoQuality.allCases
        XCTAssertEqual(choices, [.small, .sharp, .best])
        let hdSettings = choices.map { $0.settings(width: 1920, height: 1080) }
        XCTAssertEqual(hdSettings.map(\.bitsPerSecond), [580_000, 1_150_000, 3_200_000])
        XCTAssertEqual(hdSettings.map(\.framesPerSecond), [15, 30, 30])
        XCTAssertEqual(choices.map(\.megabytesPerHour), [175, 380, 850])
        XCTAssertEqual(hdSettings.map(\.quality), [0.5, 0.65, 0.75])
        for quality in choices {
            let hd = quality.settings(width: 1920, height: 1080)
            XCTAssertEqual(hd, quality.settings(width: 1080, height: 1920))
            XCTAssertGreaterThan(quality.settings(width: 3840, height: 2160).bitsPerSecond, hd.bitsPerSecond)
            XCTAssertGreaterThan(quality.settings(width: 320, height: 180).bitsPerSecond, 0)
        }
    }
}
