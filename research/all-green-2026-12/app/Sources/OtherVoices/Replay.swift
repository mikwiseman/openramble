import DictationCore
import Foundation
import LocalASR

// This file gets no reference text, speaker boundaries or expected answers.
private struct Plan: Decodable {
    let enroll: [String: [String]]
    let takes: [Take]

    struct Take: Decodable {
        let id: String
        let profiles: [String]
    }
}

private struct Verdict: Encodable {
    let keep: Bool
    let reason: String
    let whole: Float?
    let best: Float?
    let voiced: Double
    let ms: Double

    var decision: VoiceLockDecision {
        guard !keep, let best else { return .keep(.similarityUnavailable) }
        return .suppressStranger(score: best)
    }
}

private struct Word: Encodable {
    let text: String
    let start: Double
    let end: Double
}

private struct Observation: Encodable {
    let id: String
    let text: String
    let words: [Word]
    let whole: [String: Verdict]
    let sections: [Range<Int>]
    let phrase: [String: [Verdict]]
    let kept: [String: [Int]]
    let phraseMS: [String: Double]
    let enrolled: [String: Double]
}

private enum Failure: Error {
    case usage, invalidPCM, modelUnavailable, releaseWindow
}

private func milliseconds(since start: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: .now).components
    return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
}

private func samples(_ root: URL, _ id: String) throws -> [Float] {
    guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
        throw Failure.invalidPCM
    }
    let data = try Data(contentsOf: root.appending(path: id + ".f32"))
    guard !data.isEmpty, data.count.isMultiple(of: 4) else { throw Failure.invalidPCM }
    var pcm = [Float](repeating: 0, count: data.count / 4)
    _ = pcm.withUnsafeMutableBytes { data.copyBytes(to: $0) }
    guard pcm.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else { throw Failure.invalidPCM }
    return pcm
}

@main
private struct Replay {
    let diarizer = CoreMLSpeakerDiarizer()
    let gate = VoiceLockGate()
    let device = "replay"
    let model: URL

    func enroll(_ clips: [String], in root: URL) async throws -> VoiceLockProfile? {
        var profile: VoiceLockProfile?
        for id in clips {
            let pcm = try samples(root, id)
            let stats = VoiceLockGate.analyzeAudio(samples: pcm)
            guard gate.isCleanEnrollmentCandidate(stats: stats) else { continue }
            guard let embedding = await diarizer.voiceEmbedding(samples: pcm, modelDirectory: model)
            else { throw Failure.modelUnavailable }
            profile = gate.enroll(profile: profile, embedding: embedding,
                                  stats: stats, activeDeviceUID: device)
            if let profile, profile.isReady { return profile }
        }
        return profile
    }

    func evaluate(_ pcm: [Float], profile: VoiceLockProfile?) async -> Verdict {
        let start = ContinuousClock.now
        let stats = VoiceLockGate.analyzeAudio(samples: pcm)
        if let reason = gate.precheckFailOpen(stats: stats, activeDeviceUID: device, profile: profile) {
            return Verdict(keep: true, reason: reason.rawValue, whole: nil, best: nil,
                           voiced: stats.voicedSeconds, ms: milliseconds(since: start))
        }
        let score = await diarizer.voiceSimilarity(samples: pcm, against: profile?.embedding ?? [],
                                                   modelDirectory: model)
        let decision = gate.evaluate(stats: stats, wholeSimilarity: score?.whole,
                                     maxSubWindowSimilarity: score?.maxSubWindow,
                                     activeDeviceUID: device, profile: profile)
        let reason: String
        switch decision {
        case .keep(let why): reason = why.rawValue
        case .suppressStranger: reason = "suppressStranger"
        }
        return Verdict(keep: decision.shouldKeep, reason: reason, whole: score?.whole,
                       best: score?.maxSubWindow, voiced: stats.voicedSeconds, ms: milliseconds(since: start))
    }

    static func main() async {
        do {
            try await Task(priority: .background) { try await run() }.value
        } catch {
            // Suppress Foundation errors containing paths or input text.
            let reason = (error as? Failure).map { String(describing: $0) } ?? "input or inference failure"
            FileHandle.standardError.write(Data("Replay failed: \(reason)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { throw Failure.usage }
        let root = URL(filePath: args[1], directoryHint: .isDirectory)
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: root.appending(path: "plan.json")))
        let replay = Replay(model: URL(filePath: args[3], directoryHint: .isDirectory))
        var profiles = [String: VoiceLockProfile]()
        for (key, clips) in plan.enroll.sorted(by: { $0.key < $1.key }) {
            try checkWindow()
            profiles[key] = try await replay.enroll(clips, in: root)
        }
        print("Ready profiles: \(profiles.values.filter(\.isReady).count)/\(plan.enroll.count)")
        let engine = OreAdapter(threadCount: 1, gpuEnabled: false)
        try await engine.loadModels(from: URL(filePath: args[2], directoryHint: .isDirectory))
        let url = root.appending(path: "observations.jsonl")
        try Data().write(to: url, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for take in plan.takes {
            try checkWindow()
            let pcm = try samples(root, take.id)
            let result = try await engine.transcribe(samples: pcm, timestamps: true)
            let cutStart = ContinuousClock.now
            let sections = VoiceLockPhrases.ranges(in: pcm)
            let cutMS = milliseconds(since: cutStart)
            var scores = [String: Verdict]()
            var phrase = [String: [Verdict]]()
            var kept = [String: [Int]]()
            var times = [String: Double]()
            var enrolled = [String: Double]()
            for key in take.profiles {
                guard plan.enroll[key] != nil else { throw Failure.usage }
                let profile = profiles[key]
                enrolled[key] = profile?.enrolledSeconds ?? 0
                let whole = await replay.evaluate(pcm, profile: profile)
                scores[key] = whole
                let start = ContinuousClock.now
                var checks: [Verdict] = []
                if sections.count == 1 {
                    checks = [whole]
                } else {
                    for range in sections {
                        checks.append(await replay.evaluate(Array(pcm[range]), profile: profile))
                    }
                }
                kept[key] = VoiceLockPhrases.keptIndices(
                    words: result.words, ranges: sections, decisions: checks.map(\.decision)
                )
                times[key] = cutMS + milliseconds(since: start) + (sections.count == 1 ? whole.ms : 0)
                phrase[key] = checks
            }
            let words = result.words.map { Word(text: $0.text, start: $0.start, end: $0.end) }
            let observation = Observation(id: take.id, text: result.text, words: words, whole: scores,
                                          sections: sections, phrase: phrase, kept: kept,
                                          phraseMS: times, enrolled: enrolled)
            try output.write(contentsOf: encoder.encode(observation) + Data([10]))
        }
        await engine.unload()
        await replay.diarizer.unload()
    }

    static func checkWindow() throws {
        if FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.openramble/release-window") {
            throw Failure.releaseWindow
        }
    }
}
