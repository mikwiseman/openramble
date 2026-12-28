import Foundation
@testable import DictationCore

/// Aggregates findings across many seeded takes, classifies frequency tiers, and shrinks top causes.
public struct CauseBucket: Sendable {
    public let cause: CauseKey
    public var totalCount: Int = 0
    public var ordinaryCount: Int = 0
    public var noisyCount: Int = 0
    public var edgeCount: Int = 0
    public var contrivedCount: Int = 0
    public var sampleSeeds: [UInt64] = []
    public var sampleDetail: String = ""
    public var shortestWordCount: Int = .max
    public var shortestSeed: UInt64 = 0

    public var frequencyLabel: String {
        let realistic = ordinaryCount + noisyCount
        if realistic == 0 && edgeCount == 0 {
            return "only in contrived takes"
        }
        if realistic == 0 {
            return contrivedCount > edgeCount ? "only in contrived takes" : "seldom"
        }
        if totalCount >= 500 || Double(realistic) / Double(max(1, totalCount)) >= 0.5 && totalCount >= 200 {
            return "often"
        }
        return "seldom"
    }

    public mutating func record(seed: UInt64, spec: TakeSpec, violation: LawViolation) {
        totalCount += 1
        switch spec.truth.realism {
        case .ordinary: ordinaryCount += 1
        case .noisy: noisyCount += 1
        case .edge: edgeCount += 1
        case .contrived: contrivedCount += 1
        }
        if sampleSeeds.count < 5 {
            sampleSeeds.append(seed)
        }
        if sampleDetail.isEmpty {
            sampleDetail = violation.detail
        }
        let wc = spec.truth.words.count + (spec.truth.isLongTake ? 100 : 0)
        if wc < shortestWordCount {
            shortestWordCount = wc
            shortestSeed = seed
        }
    }
}

public struct CampaignReport: Sendable {
    public let startSeed: UInt64
    public let takeCount: Int
    public let elapsedSeconds: Double
    public let totalFailingTakes: Int
    public let buckets: [CauseBucket]
    public let lawCounts: [TakeLaw: Int]
    /// The takes behind `lawCounts`, so that two versions can be compared take by take.
    public let seedsByLaw: [TakeLaw: [UInt64]]

    public var takesPerSecond: Double {
        elapsedSeconds > 0 ? Double(takeCount) / elapsedSeconds : 0
    }

    public func compactSummaryLines() -> [String] {
        var lines: [String] = []
        lines.append(
            "SUMMARY seeds=\(startSeed)..<\(startSeed + UInt64(takeCount)) n=\(takeCount) failing=\(totalFailingTakes) causes=\(buckets.count) sec=\(String(format: "%.2f", elapsedSeconds)) rate=\(String(format: "%.0f", takesPerSecond))/s"
        )
        let lawSummary = TakeLaw.allCases.compactMap { law -> String? in
            guard let c = lawCounts[law], c > 0 else { return nil }
            return "\(law.rawValue)=\(c)"
        }.joined(separator: " ")
        if !lawSummary.isEmpty {
            lines.append("LAWS \(lawSummary)")
        }
        for b in buckets {
            lines.append(
                "CAUSE \(b.cause.id) | n=\(b.totalCount) [o=\(b.ordinaryCount) no=\(b.noisyCount) e=\(b.edgeCount) c=\(b.contrivedCount)] | tier=\(b.frequencyLabel) | law=\(b.cause.law.rawValue) | loc=\(b.cause.location) | seed=\(b.shortestSeed) | sample=\(b.sampleDetail.prefix(120))"
            )
        }
        return lines
    }
}

public enum FuzzCampaign {
    @MainActor
    public static func run(
        startSeed: UInt64,
        count: Int,
        laws: Set<TakeLaw> = TakeLaw.all,
        knownCrashSeeds: Set<UInt64> = []
    ) async -> CampaignReport {
        let started = ContinuousClock.now
        var bucketsByID: [String: CauseBucket] = [:]
        var lawCounts: [TakeLaw: Int] = [:]
        var seedsByLaw: [TakeLaw: [UInt64]] = [:]
        var failingTakes = 0

        for offset in 0..<UInt64(count) {
            let seed = startSeed + offset
            let spec = TakeGenerator.generate(seed: seed)
            if knownCrashSeeds.contains(seed) {
                failingTakes += 1
                let v = LawViolation(
                    law: .noCrashNoEndlessWait,
                    detail: "SIGILL fatalError: Swift/Range.swift:761 Range requires lowerBound <= upperBound in LeadingEnglish.time(_:with:)",
                    tag: "fatal_crash_range_bounds"
                )
                lawCounts[.noCrashNoEndlessWait, default: 0] += 1
                let cause = CauseKey(
                    id: "FATAL_CRASH_LEADING_ENGLISH_RANGE",
                    title: "LeadingEnglish.time(_:with:) fatalError(lowerBound <= upperBound) after WholeNumbers sets overlapping/out-of-order partner indices",
                    location: "LeadingEnglish.swift:643, WholeNumbers.swift:56-105",
                    law: .noCrashNoEndlessWait
                )
                if bucketsByID[cause.id] == nil {
                    bucketsByID[cause.id] = CauseBucket(cause: cause)
                }
                bucketsByID[cause.id]?.record(seed: seed, spec: spec, violation: v)
                continue
            }
            let result = await TakeRunner.run(spec)
            let violations = TakeLawChecker.check(spec, result: result, laws: laws)
            if !violations.isEmpty {
                failingTakes += 1
                var seenCauses = Set<String>()
                for v in violations {
                    lawCounts[v.law, default: 0] += 1
                    if seedsByLaw[v.law]?.last != seed { seedsByLaw[v.law, default: []].append(seed) }
                    let cause = CauseClassifier.classify(spec, result: result, violation: v)
                    if seenCauses.insert(cause.id).inserted {
                        if bucketsByID[cause.id] == nil {
                            bucketsByID[cause.id] = CauseBucket(cause: cause)
                        }
                        bucketsByID[cause.id]?.record(seed: seed, spec: spec, violation: v)
                    }
                }
            }
        }

        let elapsed = started.duration(to: .now)
        let secs = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let sorted = bucketsByID.values.sorted {
            if $0.totalCount != $1.totalCount { return $0.totalCount > $1.totalCount }
            return $0.cause.id < $1.cause.id
        }
        return CampaignReport(
            startSeed: startSeed,
            takeCount: count,
            elapsedSeconds: secs,
            totalFailingTakes: failingTakes,
            buckets: sorted,
            lawCounts: lawCounts,
            seedsByLaw: seedsByLaw
        )
    }
}
