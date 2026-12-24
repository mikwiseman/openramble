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
    /// Maximum distance from a 40 ms slot center (`(k + 0.5) * 0.04 s`) for a
    /// picture to count for that slot. Leaves a genuinely dropped 25 fps frame
    /// (40 ms away) as `.unseen` while absorbing ±10 ms camera jitter and
    /// cleanly sampling 30 fps cameras.
    public static let defaultMaxDistanceSeconds = 0.030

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
        let count = sortedOffsets.count

        for slot in 0..<frameCount {
            let center = (Double(slot) + 0.5) * frameDurationSeconds
            while cursor + 1 < count && sortedOffsets[cursor + 1].offset <= center {
                cursor += 1
            }

            var bestIndex: Int?
            var bestDistance = maxDistanceSeconds
            for candidate in [cursor, cursor + 1] where candidate < count {
                let distance = abs(sortedOffsets[candidate].offset - center)
                if distance <= bestDistance {
                    bestDistance = distance
                    bestIndex = candidate
                }
            }

            if let bestIndex {
                grid[slot] = sortedOffsets[bestIndex].picture
            }
        }
        return grid
    }
}
