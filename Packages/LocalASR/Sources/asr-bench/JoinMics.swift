import Foundation
import LocalASR

/// CLI subcommand: `asr-bench join-mics INPUT.wav OUTPUT.wav [...]`
///
/// Joins a multi-channel (3-channel MacBook) WAV into a single mono WAV using
/// `ore_mics` (offline second pass by default, or causal streaming) so real
/// MacBook recordings can be evaluated offline with `asr-bench transcribe` or
/// external scorers.
func joinMics(_ operands: [String]) -> Never {
    guard operands.count >= 2 else {
        print("""
        Usage:
          asr-bench join-mics INPUT.wav OUTPUT.wav [options]

        Options:
          --mode offline|streaming|live   Join mode (default: offline)
          --rate 16000|48000         Output sample rate (default: 16000)
          --speaker WEIGHT.bin       Optional WeSpeaker weight.bin for Voice Lock marks
          --owner OWNER.wav          Optional owner voice sample WAV (requires --speaker)
          --rtf-prior PATH           Optional 1,025-bin owner direction RTF prior file (.orr1)
          --enroll-rtf-prior PATH    Enroll INPUT.wav into PATH (.orr1) before joining
          --rounds N                 Offline cACGMM EM rounds (default: 0 = engine default)
          --no-head-track            Disable offline moving-head localization
        """)
        exit(64)
    }

    let inputURL = URL(fileURLWithPath: operands[0])
    let outputURL = URL(fileURLWithPath: operands[1])
    var mode: OreThreeMicJoiner.Mode = .offline
    var rate = 16_000
    var speakerURL: URL?
    var ownerURL: URL?
    var rtfPriorURL: URL?
    var enrollRTFPriorURL: URL?
    var rounds = 0
    var headTrack = true

    var index = 2
    while index < operands.count {
        let arg = operands[index]
        switch arg {
        case "--mode":
            index += 1
            guard index < operands.count, let parsed = OreThreeMicJoiner.Mode(rawValue: operands[index]) else {
                print("Error: --mode must be offline, streaming, or live")
                exit(64)
            }
            mode = parsed
        case "--rate":
            index += 1
            guard index < operands.count, let parsed = Int(operands[index]) else {
                print("Error: --rate must be 16000 or 48000")
                exit(64)
            }
            rate = parsed
        case "--speaker":
            index += 1
            guard index < operands.count else { exit(64) }
            speakerURL = URL(fileURLWithPath: operands[index])
        case "--owner":
            index += 1
            guard index < operands.count else { exit(64) }
            ownerURL = URL(fileURLWithPath: operands[index])
        case "--rtf-prior":
            index += 1
            guard index < operands.count else { exit(64) }
            rtfPriorURL = URL(fileURLWithPath: operands[index])
        case "--enroll-rtf-prior":
            index += 1
            guard index < operands.count else { exit(64) }
            enrollRTFPriorURL = URL(fileURLWithPath: operands[index])
        case "--rounds":
            index += 1
            guard index < operands.count, let parsed = Int(operands[index]) else { exit(64) }
            rounds = parsed
        case "--no-head-track":
            headTrack = false
        default:
            print("Error: unknown option \(arg)")
            exit(64)
        }
        index += 1
    }

    do {
        if let enrollURL = enrollRTFPriorURL {
            let enrolled = try OreThreeMicJoiner.enrollRTFPrior(inputURL: inputURL, priorURL: enrollURL)
            print("enroll-rtf-prior: updated=\(enrolled ? "yes" : "no") path=\(enrollURL.path)")
        }
        let result = try OreThreeMicJoiner.joinWAV(
            inputURL: inputURL,
            outputURL: outputURL,
            mode: mode,
            outputSampleRate: rate,
            speakerWeightsURL: speakerURL,
            ownerWAVURL: ownerURL,
            rtfPriorURL: rtfPriorURL,
            rounds: rounds,
            headTrack: headTrack
        )
        let duration = Double(result.inputFrames) / Double(result.inputSampleRate)
        print(
            String(
                format: "join-mics: mode=%@ in=%dHz/%dch/%.2fs out=%dHz/1ch/%dsmp voice_lock=%@ wall=%.2fms",
                mode.rawValue,
                result.inputSampleRate,
                result.inputChannels,
                duration,
                result.outputSampleRate,
                result.outputFrames,
                result.usedVoiceLock ? "yes" : "no",
                result.elapsedMilliseconds
            )
        )
        exit(0)
    } catch {
        print("Error: \(error.localizedDescription)")
        exit(70)
    }
}
