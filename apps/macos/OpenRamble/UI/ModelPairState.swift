import LocalASR

/// Combines the main OpenRamble Voice model state and the companion speaker identification bundle
/// into one download progress bar and byte counter.
enum ModelPairState {
    static func combine(
        main: ModelState,
        speaker: ModelState,
        mainTotalBytes: Int64,
        speakerTotalBytes: Int64,
        mainFileCount: Int,
        speakerFileCount: Int
    ) -> ModelState {
        if case .deleting = main { return .deleting }
        if case .deleting = speaker { return .deleting }

        let normalizedMainBytes = max(0, mainTotalBytes)
        let normalizedSpeakerBytes = max(0, speakerTotalBytes)
        let normalizedMainFiles = max(1, mainFileCount)
        let normalizedSpeakerFiles = max(0, speakerFileCount)

        switch main {
        case .downloading(let received, let reportedTotal):
            let mainSize = reportedTotal > 0 ? reportedTotal : normalizedMainBytes
            let total = mainSize + (speaker.isReady ? 0 : normalizedSpeakerBytes)
            return .downloading(
                receivedBytes: max(0, received),
                totalBytes: max(max(0, received), total)
            )
        case .verifying(let checked, let reportedTotal):
            let mainCount = reportedTotal > 0 ? reportedTotal : normalizedMainFiles
            let total = mainCount + (speaker.isReady ? 0 : normalizedSpeakerFiles)
            return .verifying(checked: max(0, checked), total: max(1, total))
        case .ready(let directory):
            switch speaker {
            case .downloading(let received, let reportedTotal):
                let speakerSize = reportedTotal > 0 ? reportedTotal : normalizedSpeakerBytes
                let combinedReceived = normalizedMainBytes + max(0, received)
                let combinedTotal = normalizedMainBytes + max(max(0, received), speakerSize)
                return .downloading(receivedBytes: combinedReceived, totalBytes: combinedTotal)
            case .verifying(let checked, let reportedTotal):
                let speakerCount = reportedTotal > 0 ? reportedTotal : normalizedSpeakerFiles
                let combinedTotal = max(1, normalizedMainFiles + speakerCount)
                return .verifying(checked: normalizedMainFiles + max(0, checked), total: combinedTotal)
            case .ready, .notInstalled, .repairRequired, .failed, .deleting:
                // Dictation only depends on the speech model; missing or failed speaker ID stays
                // surfaced inside the unified Voice card without blocking dictation readiness.
                return .ready(directory: directory)
            }
        case .notInstalled, .repairRequired, .failed:
            switch speaker {
            case .downloading(let received, let reportedTotal):
                let speakerSize = reportedTotal > 0 ? reportedTotal : normalizedSpeakerBytes
                let total = normalizedMainBytes + max(max(0, received), speakerSize)
                return .downloading(receivedBytes: max(0, received), totalBytes: total)
            case .verifying:
                let total = normalizedMainBytes + normalizedSpeakerBytes
                return .downloading(receivedBytes: normalizedSpeakerBytes, totalBytes: max(1, total))
            case .ready, .notInstalled, .repairRequired, .failed, .deleting:
                return main
            }
        case .deleting:
            return .deleting
        }
    }

    static func remainingBytes(
        main: ModelState,
        speaker: ModelState,
        mainTotalBytes: Int64,
        speakerTotalBytes: Int64,
        engineRejectedMainModel: Bool
    ) -> Int64 {
        let normalizedMainBytes = max(0, mainTotalBytes)
        let normalizedSpeakerBytes = max(0, speakerTotalBytes)
        let speakerNeeded = speaker.isReady ? 0 : normalizedSpeakerBytes
        let mainNeeded: Int64 = if !main.isReady || engineRejectedMainModel {
            normalizedMainBytes
        } else {
            0
        }
        return mainNeeded + speakerNeeded
    }

    /// Bytes already downloaded by the companion speaker model during a
    /// combined install. Returns zero when the speaker download failed or was
    /// not needed so progress never jumps ahead on an offline Mac.
    static func completedSpeakerOffset(
        neededSpeaker: Bool,
        speakerState: ModelState,
        speakerTotalBytes: Int64
    ) -> Int64 {
        guard neededSpeaker, speakerState.isReady else { return 0 }
        return max(0, speakerTotalBytes)
    }
}
