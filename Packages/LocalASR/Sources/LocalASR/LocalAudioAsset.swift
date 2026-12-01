import AVFoundation
import Foundation

/// The local-file-only media boundary inside LocalASR.
///
/// Allows `AVAssetReader` to decode video and multi-track audio containers
/// (MOV, MP4, Opus-in-MP4, layered Voice Memos) while refusing every non-file
/// URL and disabling external media references so decoding can never touch the
/// network. Allowlisted in `scripts/check-network-surface.sh` beside
/// `LocalRecordingAsset.swift`.
public enum LocalAudioAsset {
    public enum Failure: Error, Sendable, Equatable {
        case notAFile
        case missing
    }

    public static func make(url: URL) throws -> AVURLAsset {
        guard url.isFileURL, url.scheme == "file", url.host == nil else {
            throw Failure.notAFile
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw Failure.missing
        }
        return AVURLAsset(
            url: url,
            options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                AVURLAssetPreferPreciseDurationAndTimingKey: true,
            ]
        )
    }
}
