import Foundation

/// One processed mouth picture stamped with its camera capture clock time.
public struct TimedLipPicture: Sendable, Equatable {
    public let capturedAt: ContinuousClock.Instant
    public let picture: LipPicture

    public init(capturedAt: ContinuousClock.Instant, picture: LipPicture) {
        self.capturedAt = capturedAt
        self.picture = picture
    }
}

/// Aligns timestamped camera pictures onto a 25 fps grid anchored at the
/// take's first microphone sample (`ANSWERS.md`: "by the clock times of camera
/// and microphone, not by counting pictures").
public enum LipPictureGrid {
    public static let framesPerSecond = 25
    public static let frameDurationSeconds = 1.0 / Double(framesPerSecond) // 0.04 s
    /// Half of one 40 ms slot (`0.020 s`), ensuring each camera picture fills
    /// at most one 25 fps slot and dropped or low-fps frames stay `.unseen`
    /// instead of duplicating a frozen mouth across adjacent slots.
    public static let defaultMaxDistanceSeconds = 0.020

    /// Places `timedPictures` onto a 25 fps grid covering `sampleCount / 640`
    /// pictures starting at `audioStart`.
    ///
    /// Returns `nil` if `audioStart` is missing ("No clock time for the sound:
    /// no lips in this take") or audio is shorter than one 40 ms picture.
    /// Slots with no ready picture within `maxDistanceSeconds` are `.unseen`.
    public static func place(
        _ timedPictures: [TimedLipPicture],
        audioStart: ContinuousClock.Instant?,
        sampleCount: Int,
        maxDistanceSeconds: Double = defaultMaxDistanceSeconds
    ) -> [LipPicture]? {
        guard let audioStart else { return nil }
        let frameCount = sampleCount / LipVoiceMatcher.samplesPerPicture
        guard frameCount > 0 else { return nil }
        guard !timedPictures.isEmpty else {
            return [LipPicture](repeating: .unseen, count: frameCount)
        }

        let sortedOffsets: [(offset: Double, picture: LipPicture)] = timedPictures
            .map { entry in
                let delta = audioStart.duration(to: entry.capturedAt)
                let seconds = Double(delta.components.seconds) + Double(delta.components.attoseconds) / 1e18
                return (seconds, entry.picture)
            }
            .sorted { $0.offset < $1.offset }

        var grid = [LipPicture](repeating: .unseen, count: frameCount)
        var cursor = 0
        var lastAssigned = -1
        let count = sortedOffsets.count

        for slot in 0..<frameCount {
            let center = (Double(slot) + 0.5) * frameDurationSeconds
            while cursor + 1 < count && sortedOffsets[cursor + 1].offset <= center {
                cursor += 1
            }

            var bestIndex: Int?
            var bestDistance = maxDistanceSeconds + 1e-12
            let firstCandidate = max(cursor, lastAssigned + 1)
            let lastCandidate = min(count - 1, max(cursor + 1, lastAssigned + 1))
            if firstCandidate <= lastCandidate {
                for candidate in firstCandidate...lastCandidate {
                    let distance = abs(sortedOffsets[candidate].offset - center)
                    if distance < bestDistance {
                        bestDistance = distance
                        bestIndex = candidate
                    }
                }
            }

            if let bestIndex {
                grid[slot] = sortedOffsets[bestIndex].picture
                lastAssigned = bestIndex
            }
        }
        return grid
    }
}
