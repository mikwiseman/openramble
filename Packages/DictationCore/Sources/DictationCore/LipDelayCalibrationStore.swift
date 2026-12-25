import Foundation

/// Strictly on-device JSON persistence for `LipDelayCalibration`, keyed per
/// `(camera, microphone)` pair (`lips-voice-delay.json`). Excluded from backups
/// via `LocalFile.writeOutOfBackup`, never logged, and deleted when "My lips"
/// is turned off or when the user chooses "Forget my voice".
public struct LipDelayCalibrationStore: Sendable {
    private struct Entry: Codable, Sendable, Equatable {
        var pair: LipVoiceDevicePair
        var calibration: LipDelayCalibration
    }

    private struct Archive: Codable, Sendable {
        var version: Int
        var entries: [Entry]
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    private static func isValid(_ calibration: LipDelayCalibration) -> Bool {
        calibration.minDelay <= calibration.maxDelay
            && calibration.weightedFitSums.count == (calibration.maxDelay - calibration.minDelay + 1)
            && calibration.totalFrames >= 0
            && calibration.weightedFitSums.allSatisfy(\.isFinite)
    }

    public func loadAll() -> [LipVoiceDevicePair: LipDelayCalibration] {
        guard let data = FileManager.default.contents(atPath: fileURL.path),
              let archive = try? JSONDecoder().decode(Archive.self, from: data) else {
            return [:]
        }
        var result: [LipVoiceDevicePair: LipDelayCalibration] = [:]
        for entry in archive.entries where Self.isValid(entry.calibration) {
            result[entry.pair] = entry.calibration
        }
        return result
    }

    public func load(for pair: LipVoiceDevicePair) -> LipDelayCalibration? {
        loadAll()[pair]
    }

    public func save(_ calibration: LipDelayCalibration, for pair: LipVoiceDevicePair) throws {
        guard Self.isValid(calibration) else { return }
        var all = loadAll()
        all[pair] = calibration
        let entries = all.keys
            .sorted {
                if $0.cameraUID != $1.cameraUID { return $0.cameraUID < $1.cameraUID }
                return $0.microphoneUID < $1.microphoneUID
            }
            .compactMap { key in all[key].map { Entry(pair: key, calibration: $0) } }

        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(Archive(version: 1, entries: entries)), to: fileURL)
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
