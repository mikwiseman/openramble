import Foundation
import XCTest
@testable import DictationCore

final class LipDelayCalibrationStoreTests: XCTestCase {
    private func makeTempFileURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "openramble-lip-delay-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "lips-voice-delay.json", directoryHint: .notDirectory)
    }

    private func makeCalibration(delay: Int, frames: Int = 800) -> LipDelayCalibration {
        var earRows: [[Float]] = []
        for t in 0..<200 {
            earRows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.23 + 0.07 * Double(c)
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        var lipRows: [[Float]] = []
        for t in 0..<200 {
            let src = ((t + delay) % 200 + 200) % 200
            lipRows.append(earRows[src])
        }
        let lips = LipAudioEmbedding(rows: lipRows)
        let ear = LipAudioEmbedding(rows: earRows)
        let seen = [Bool](repeating: true, count: 200)
        var cal = LipDelayCalibration()
        let repeats = max(1, frames / 200)
        for _ in 0..<repeats {
            cal.add(lips: lips, ear: ear, seen: seen)
        }
        return cal
    }

    func testSavesAndLoadsSeparatelyPerCameraAndMicrophonePairOutOfBackup() throws {
        let url = try makeTempFileURL()
        let store = LipDelayCalibrationStore(fileURL: url)

        let pairBuiltIn = LipVoiceDevicePair(cameraUID: "FaceTime-HD", microphoneUID: "BuiltInMic")
        let pairBluetooth = LipVoiceDevicePair(cameraUID: "FaceTime-HD", microphoneUID: "AirPods-UID")
        let pairExternalCam = LipVoiceDevicePair(cameraUID: "USB-Webcam|1", microphoneUID: "BuiltInMic")

        let calBuiltIn = makeCalibration(delay: 1)
        let calBluetooth = makeCalibration(delay: 5)
        let calExternal = makeCalibration(delay: -2)

        try store.save(calBuiltIn, for: pairBuiltIn)
        try store.save(calBluetooth, for: pairBluetooth)
        try store.save(calExternal, for: pairExternalCam)

        XCTAssertEqual(store.load(for: pairBuiltIn), calBuiltIn)
        XCTAssertEqual(store.load(for: pairBluetooth), calBluetooth)
        XCTAssertEqual(store.load(for: pairExternalCam), calExternal)
        XCTAssertEqual(store.loadAll().count, 3)

        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true, "delay calibration must stay out of backups")
    }

    func testClearDeletesSavedFileAndIsIdempotent() throws {
        let url = try makeTempFileURL()
        let store = LipDelayCalibrationStore(fileURL: url)
        let pair = LipVoiceDevicePair(cameraUID: "cam", microphoneUID: "mic")

        try store.save(makeCalibration(delay: 2), for: pair)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        try store.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(store.load(for: pair))
        XCTAssertTrue(store.loadAll().isEmpty)

        // Second clear when already absent succeeds without throwing.
        try store.clear()
    }

    func testCorruptFileFailsOpenToEmpty() throws {
        let url = try makeTempFileURL()
        try Data("not-json".utf8).write(to: url)
        let store = LipDelayCalibrationStore(fileURL: url)
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertNil(store.load(for: LipVoiceDevicePair(cameraUID: "cam", microphoneUID: "mic")))
    }
}
