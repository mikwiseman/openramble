import Foundation

/// Strictly numeric per-day dictation counters (`YYYY-MM-DD`).
/// Never stores transcript text, words, filenames, or application names.
public struct DailyRambleCounts: Codable, Sendable, Equatable {
    public var dayKey: String
    public var takeCount: Int
    public var wordCount: Int
    public var audioSeconds: Double
    public var noisyRescues: Int

    public init(
        dayKey: String,
        takeCount: Int = 0,
        wordCount: Int = 0,
        audioSeconds: Double = 0,
        noisyRescues: Int = 0
    ) {
        self.dayKey = dayKey
        self.takeCount = max(0, takeCount)
        self.wordCount = max(0, wordCount)
        self.audioSeconds = max(0, audioSeconds)
        self.noisyRescues = max(0, noisyRescues)
    }
}

/// Strictly numeric input for recording one completed ramble into local stats.
public struct RambleTakeMetrics: Sendable, Equatable {
    public let wordCount: Int
    public let audioSeconds: Double
    public let wasNoisyVoiceLockRescue: Bool
    public let recordedAt: Date

    public init(
        wordCount: Int,
        audioSeconds: Double,
        wasNoisyVoiceLockRescue: Bool = false,
        recordedAt: Date = Date()
    ) {
        self.wordCount = max(0, wordCount)
        self.audioSeconds = max(0, audioSeconds)
        self.wasNoisyVoiceLockRescue = wasNoisyVoiceLockRescue
        self.recordedAt = recordedAt
    }

    /// Counts spoken words without retaining or storing the text itself.
    public static func countWords(in text: String) -> Int {
        var count = 0
        var inWord = false
        for ch in text {
            if ch.isLetter || ch.isNumber {
                if !inWord {
                    count += 1
                    inWord = true
                }
            } else if ch != "'" && ch != "’" && ch != "-" {
                inWord = false
            }
        }
        return count
    }
}

/// Strictly numeric lifetime and daily dictation telemetry snapshot.
/// Never persists a single word of transcript or any user-identifying text.
public struct RambleStatsSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let typingBaselineWPM: Double = 53.0
    public static let maxStoredDays = 365

    public var schemaVersion: Int
    public var totalTakes: Int
    public var totalWords: Int
    public var totalAudioSeconds: Double
    public var longestRambleSeconds: Double
    public var longestRambleWords: Int
    public var noisyVoiceLockRescues: Int
    public var dailyCounts: [DailyRambleCounts]

    public init(
        totalTakes: Int = 0,
        totalWords: Int = 0,
        totalAudioSeconds: Double = 0,
        longestRambleSeconds: Double = 0,
        longestRambleWords: Int = 0,
        noisyVoiceLockRescues: Int = 0,
        dailyCounts: [DailyRambleCounts] = []
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.totalTakes = max(0, totalTakes)
        self.totalWords = max(0, totalWords)
        self.totalAudioSeconds = max(0, totalAudioSeconds)
        self.longestRambleSeconds = max(0, longestRambleSeconds)
        self.longestRambleWords = max(0, longestRambleWords)
        self.noisyVoiceLockRescues = max(0, noisyVoiceLockRescues)
        self.dailyCounts = dailyCounts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        totalTakes = max(0, try c.decodeIfPresent(Int.self, forKey: .totalTakes) ?? 0)
        totalWords = max(0, try c.decodeIfPresent(Int.self, forKey: .totalWords) ?? 0)
        totalAudioSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .totalAudioSeconds) ?? 0)
        longestRambleSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .longestRambleSeconds) ?? 0)
        longestRambleWords = max(0, try c.decodeIfPresent(Int.self, forKey: .longestRambleWords) ?? 0)
        noisyVoiceLockRescues = max(0, try c.decodeIfPresent(Int.self, forKey: .noisyVoiceLockRescues) ?? 0)
        dailyCounts = try c.decodeIfPresent([DailyRambleCounts].self, forKey: .dailyCounts) ?? []
    }

    public var averageWPM: Double {
        guard totalAudioSeconds > 0 else { return 0 }
        return Double(totalWords) / (totalAudioSeconds / 60.0)
    }

    public var speedMultiplierVsTyping: Double {
        guard Self.typingBaselineWPM > 0 else { return 0 }
        return averageWPM / Self.typingBaselineWPM
    }

    /// Estimated minutes saved compared to typing at 53 WPM.
    public var minutesReclaimed: Double {
        let typingMinutes = Double(totalWords) / Self.typingBaselineWPM
        let speakingMinutes = totalAudioSeconds / 60.0
        return max(0, typingMinutes - speakingMinutes)
    }

    /// Consecutive active days ending on today (or yesterday if today has no takes yet).
    public func currentDailyStreak(asOf now: Date, calendar: Calendar = .current) -> Int {
        let activeDays = Set(dailyCounts.filter { $0.takeCount > 0 }.map(\.dayKey))
        guard !activeDays.isEmpty else { return 0 }

        var cursor = calendar.startOfDay(for: now)
        let todayKey = Self.dayKey(for: cursor, calendar: calendar)
        if !activeDays.contains(todayKey) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor),
                  activeDays.contains(Self.dayKey(for: yesterday, calendar: calendar)) else {
                return 0
            }
            cursor = yesterday
        }

        var streak = 0
        while activeDays.contains(Self.dayKey(for: cursor, calendar: calendar)) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    /// Longest consecutive active-day streak across stored daily history.
    public func longestDailyStreak(calendar: Calendar = .current) -> Int {
        let dates = dailyCounts
            .filter { $0.takeCount > 0 }
            .compactMap { Self.parseDayKey($0.dayKey, calendar: calendar) }
            .sorted()
        guard !dates.isEmpty else { return 0 }

        var longest = 1
        var current = 1
        for idx in 1..<dates.count {
            let prev = dates[idx - 1]
            let curr = dates[idx]
            if let expectedNext = calendar.date(byAdding: .day, value: 1, to: prev),
               calendar.isDate(expectedNext, inSameDayAs: curr) {
                current += 1
                if current > longest { longest = current }
            } else if !calendar.isDate(prev, inSameDayAs: curr) {
                current = 1
            }
        }
        return longest
    }

    static func dayKey(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func parseDayKey(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }
}

/// Local-only JSON store for strictly numeric `RambleStatsSnapshot` counters.
///
/// Uses `FileManager.default.contents(atPath:)`, atomic writes, backup
/// exclusion, and obeys `GhostModePolicy`.
public struct RambleStatsStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> RambleStatsSnapshot {
        guard fileURL.isFileURL,
              let data = FileManager.default.contents(atPath: fileURL.path) else {
            return RambleStatsSnapshot()
        }
        return (try? JSONDecoder().decode(RambleStatsSnapshot.self, from: data)) ?? RambleStatsSnapshot()
    }

    @discardableResult
    public func record(
        _ metrics: RambleTakeMetrics,
        ghostMode: GhostModePolicy = .inactive,
        calendar: Calendar = .current
    ) throws -> RambleStatsSnapshot {
        var snapshot = load()
        guard ghostMode.allowsStatsStoreWrite else { return snapshot }
        guard fileURL.isFileURL else {
            throw LocalFile.Failure.notAFileURL(fileURL.scheme ?? "no scheme")
        }

        snapshot.totalTakes += 1
        snapshot.totalWords += metrics.wordCount
        snapshot.totalAudioSeconds += metrics.audioSeconds
        if metrics.audioSeconds > snapshot.longestRambleSeconds {
            snapshot.longestRambleSeconds = metrics.audioSeconds
        }
        if metrics.wordCount > snapshot.longestRambleWords {
            snapshot.longestRambleWords = metrics.wordCount
        }
        if metrics.wasNoisyVoiceLockRescue {
            snapshot.noisyVoiceLockRescues += 1
        }

        let key = RambleStatsSnapshot.dayKey(for: metrics.recordedAt, calendar: calendar)
        if let idx = snapshot.dailyCounts.firstIndex(where: { $0.dayKey == key }) {
            snapshot.dailyCounts[idx].takeCount += 1
            snapshot.dailyCounts[idx].wordCount += metrics.wordCount
            snapshot.dailyCounts[idx].audioSeconds += metrics.audioSeconds
            if metrics.wasNoisyVoiceLockRescue {
                snapshot.dailyCounts[idx].noisyRescues += 1
            }
        } else {
            snapshot.dailyCounts.append(DailyRambleCounts(
                dayKey: key,
                takeCount: 1,
                wordCount: metrics.wordCount,
                audioSeconds: metrics.audioSeconds,
                noisyRescues: metrics.wasNoisyVoiceLockRescue ? 1 : 0
            ))
        }
        snapshot.dailyCounts.sort { $0.dayKey < $1.dayKey }
        if snapshot.dailyCounts.count > RambleStatsSnapshot.maxStoredDays {
            snapshot.dailyCounts.removeFirst(snapshot.dailyCounts.count - RambleStatsSnapshot.maxStoredDays)
        }

        try persist(snapshot)
        return snapshot
    }

    public func reset() throws {
        guard fileURL.isFileURL else {
            throw LocalFile.Failure.notAFileURL(fileURL.scheme ?? "no scheme")
        }
        try persist(RambleStatsSnapshot())
    }

    private func persist(_ snapshot: RambleStatsSnapshot) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folderURL = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folderURL.setResourceValues(values)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
        var file = fileURL
        try? file.setResourceValues(values)
    }
}

/// Deterministic Bauspiel architectural block sculpture coordinate generator
/// shared by macOS and iOS stats share-card renderers.
public enum BauspielSculptureLayout {
    public enum BlockShape: String, Codable, Sendable, Equatable, CaseIterable {
        case rectangle
        case square
        case arch
        case triangle
        case pillar
    }

    public enum BlockPaletteToken: String, Codable, Sendable, Equatable, CaseIterable {
        case cobalt
        case vermilion
        case ochre
        case forest
        case ink
        case cream
    }

    public struct SculptureBlock: Codable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let shape: BlockShape
        public let color: BlockPaletteToken
        /// Normalized left edge in `0...1`.
        public let x: Double
        /// Normalized bottom edge in `0...1` (`0` = resting on baseline).
        public let y: Double
        /// Normalized width (`x + width <= 1`).
        public let width: Double
        /// Normalized height (`y + height <= 1`).
        public let height: Double
        public let rotationDegrees: Double

        public init(
            id: Int,
            shape: BlockShape,
            color: BlockPaletteToken,
            x: Double,
            y: Double,
            width: Double,
            height: Double,
            rotationDegrees: Double = 0
        ) {
            self.id = id
            self.shape = shape
            self.color = color
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.rotationDegrees = rotationDegrees
        }
    }

    /// Generates a grounded, non-overlapping architectural stack of geometric
    /// blocks inside `[0, 1] x [0, 1]` derived deterministically from numeric stats.
    public static func generate(from stats: RambleStatsSnapshot, maxBlocks: Int = 18) -> [SculptureBlock] {
        let budget = max(1, maxBlocks)
        let palette: [BlockPaletteToken] = [.cobalt, .vermilion, .ochre, .forest, .ink, .cream]

        // Derive tier count (2...5) and total block target purely from numeric milestones.
        let wordTier = min(6, Int(log10(Double(max(10, stats.totalWords)))))
        let rescueBonus = min(4, stats.noisyVoiceLockRescues)
        let dayBonus = min(5, stats.dailyCounts.count)
        let targetBlocks = min(budget, max(4, 3 + wordTier + rescueBonus / 2 + dayBonus))

        var seed: UInt64 = 0x517C_C1B7_2722_0A95
        seed ^= UInt64(max(0, stats.totalWords)) &* 2_654_435_761
        seed ^= UInt64(max(0, stats.totalTakes)) &* 40_503
        seed ^= UInt64(max(0, stats.noisyVoiceLockRescues)) &* 1_000_003
        seed ^= UInt64(max(0, Int(stats.longestRambleSeconds.rounded()))) &* 97

        func nextUnit() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 11) & 0x1F_FFFF) / Double(0x20_0000)
        }

        let tierCount = min(5, max(2, Int(ceil(Double(targetBlocks) / 3.0))))
        let tierHeight = min(0.22, 0.88 / Double(tierCount))
        let verticalGap = 0.004
        let horizontalGap = 0.015

        var blocks: [SculptureBlock] = []
        var nextID = 0
        var currentY = 0.0

        for tier in 0..<tierCount {
            let remainingBlocks = targetBlocks - blocks.count
            guard remainingBlocks > 0 else { break }

            let isCrown = (tier == tierCount - 1) || (remainingBlocks == 1)
            // Taper width gently as the tower rises for architectural balance.
            let tierSpan = max(0.32, 0.86 - Double(tier) * 0.11)
            let tierLeft = (1.0 - tierSpan) / 2.0
            let slotsInTier: Int
            if isCrown {
                slotsInTier = min(remainingBlocks, 2)
            } else {
                let remainingTiers = max(1, tierCount - tier)
                slotsInTier = min(remainingBlocks, max(2, min(4, Int(ceil(Double(remainingBlocks) / Double(remainingTiers))))))
            }

            // Compute proportional widths that fit cleanly inside `tierSpan` with gaps.
            let usableWidth = max(0.1, tierSpan - horizontalGap * Double(max(0, slotsInTier - 1)))
            var rawWeights: [Double] = []
            for _ in 0..<slotsInTier {
                rawWeights.append(0.75 + nextUnit() * 0.65)
            }
            let totalWeight = rawWeights.reduce(0, +)

            var cursorX = tierLeft
            let height = min(tierHeight, max(0.06, 0.98 - currentY))
            guard currentY + height <= 1.0 else { break }

            for slot in 0..<slotsInTier {
                let w = usableWidth * (rawWeights[slot] / totalWeight)
                let shape: BlockShape
                if isCrown {
                    shape = (slot % 2 == 0) ? .triangle : .arch
                } else if tier == 0 && slot == 0 {
                    shape = .arch
                } else if w < height * 0.85 {
                    shape = .pillar
                } else if abs(w - height) < 0.05 {
                    shape = .square
                } else {
                    shape = .rectangle
                }

                let colorIdx = (nextID + tier + Int(nextUnit() * Double(palette.count))) % palette.count
                blocks.append(SculptureBlock(
                    id: nextID,
                    shape: shape,
                    color: palette[colorIdx],
                    x: cursorX,
                    y: currentY,
                    width: w,
                    height: height,
                    rotationDegrees: 0
                ))
                nextID += 1
                cursorX += w + horizontalGap
            }
            currentY += height + verticalGap
        }

        return blocks
    }
}
