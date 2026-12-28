import Foundation

/// An English take in which the first recognizer heard nobody, although the person
/// speaks: somebody beside them is as loud, or louder, and the Lock has given both up.
/// The second one, told whose voice it is, often still hears them.
///
/// Three things have to be so, or nothing is written:
///
/// 1. The person is in the take (`PersonsQuarter`).
/// 2. Somebody talks beside them, and it isn't the even noise of a full room. A talker
///    stops for breath, so the loudness goes up and down. In even noise the second one
///    invents words.
/// 3. They are the person's words. Without the Lock the second one writes the loudest
///    voice. Where it writes the same for the person, only that voice has spoken.
///
/// A whisper is another matter (`mayBeAWhisper`): Voice 5.1 hears little of it, also where
/// nobody else speaks. Without a whispered mark the second one reads it as it was recorded,
/// and nothing is compared: of a lone whisper both texts are the same.
///
/// **The numbers were chosen together** on practice takes. Another number is another rule.
enum BlankTake {
    /// In decibels: how far the loudness of the steps lies from its middle.
    static let leastSpread = 3.8, leastSpreadOfAWhisper = 2.6
    /// So much of the shorter text in the other one, and both are one voice.
    static let mostShared = 0.5

    static func mayHoldThePerson(_ voice: LeadingEarSource.Voice) -> Bool {
        quarter(voice) > PersonsQuarter.leastInABlankTake && spread(voice) > leastSpread
    }

    /// Before falling back to the whole room after an empty personal reading.
    /// The loudest voice must be a stranger's and even the owner's best
    /// quarter must be weak. Spare short takes, steady noise and known whispers.
    static func hearsOnlyABystander(_ voice: LeadingEarSource.Voice) -> Bool {
        guard !voice.mark.isEmpty, voice.lock.count.isMultiple(of: 4),
              voice.lock.allSatisfy(\.isFinite),
              column(3, of: voice).count(where: { $0 > 0.5 }) >= OthersOnly.leastVoicedSteps,
              spread(voice) > leastSpread, TaughtEnglish.isStrangers(voice),
              quarter(voice) < OthersOnly.mostLikenessUntaught else { return false }
        if let whole = voice.spokenWholeSimilarity {
            guard whole.isFinite, whole < VoiceLockGate.defaultTheta else { return false }
        }
        let marks = voice.whisperSteps
        guard !marks.isEmpty else { return true }
        guard marks.count == voice.lock.count / 4,
              marks.allSatisfy({ $0.spokenLong.isFinite && $0.whisperedLong.isFinite }),
              let best = PersonsQuarter.likeness(of: marks.map { max($0.spokenLong, $0.whisperedLong) }) else { return false }
        return best < OthersOnly.mostLikeness
    }

    /// Whether a person who never taught Ramble their whisper may be whispering.
    static func mayBeAWhisper(_ voice: LeadingEarSource.Voice) -> Bool {
        let quarter = quarter(voice)
        return quarter > PersonsQuarter.inAWhisper.lowerBound && quarter < PersonsQuarter.inAWhisper.upperBound
            && spread(voice) > leastSpreadOfAWhisper
    }

    /// - Parameters:
    ///   - text: what the second one wrote for the person.
    ///   - loudest: what it wrote of the recorded sound, told of nobody.
    static func isThePersons(_ text: String, beside loudest: String) -> Bool {
        let his = TaughtEnglish.keys(of: text), all = TaughtEnglish.keys(of: loudest)
        guard !his.isEmpty else { return false }
        guard !all.isEmpty else { return true }
        let shared = his.count - his.difference(from: all).insertions.count
        return Double(shared) / Double(min(his.count, all.count)) < mostShared
    }

    /// Of the original and isolated recordings, only one yielded a word.
    /// The first reader was also silent. Check the unmodified microphone
    /// signal for the owner, regardless of which retry returned the word.
    static func isUnconfirmedWord(_ text: String, voice: LeadingEarSource.Voice) -> Bool {
        TaughtEnglish.keys(of: text).count == 1 && quarter(voice) < PersonsQuarter.leastLikeness
    }

    /// The first reader sometimes fills a pause with one word when the
    /// whispered reading is blank. Check that word, leaving 600 ms on
    /// either side for alignment. A sound elsewhere cannot support it.
    /// On missing times, a short window or an unclear signal, keep the word.
    static func isSteadyRoom(at word: ASRResult.Word, in samples: [Float]) -> Bool {
        let rate = 16_000.0, frame = 320, margin = 30 * frame
        guard word.start.isFinite, word.end.isFinite, word.start >= 0,
              word.end <= Double(samples.count) / rate,
              (0.08...1.5).contains(word.end - word.start) else { return false }
        let start = max(0, Int(word.start * rate) - margin)
        let end = min(samples.count, Int(word.end * rate) + margin)
        var levels = [Double]()
        for lo in stride(from: start, through: end - frame, by: frame) {
            var sum = 0.0, energy = 0.0
            for sample in samples[lo..<(lo + frame)] {
                let x = Double(sample)
                sum += x
                energy += x * x
            }
            let mean = sum / Double(frame)
            let power = energy / Double(frame) - mean * mean
            guard power.isFinite else { return false }
            let level = 10 * log10(max(0, power) + 1e-12)
            guard level < -48 else { return false }
            levels.append(level)
        }
        guard levels.count >= 10 else { return false }
        levels.sort()
        return levels[levels.count - 1] - levels[levels.count / 5] < 6
    }

    private static func column(_ number: Int, of voice: LeadingEarSource.Voice) -> [Float] {
        stride(from: number, to: voice.lock.count / 4 * 4, by: 4).map { voice.lock[$0] }
    }

    private static func quarter(_ voice: LeadingEarSource.Voice) -> Double {
        PersonsQuarter.likeness(of: column(1, of: voice)) ?? 0
    }

    private static func spread(_ voice: LeadingEarSource.Voice) -> Double {
        let loudness = column(2, of: voice).map { 20 * Double($0) }
        guard !loudness.isEmpty else { return 0 }
        let middle = loudness.reduce(0, +) / Double(loudness.count)
        return (loudness.reduce(0) { $0 + ($1 - middle) * ($1 - middle) } / Double(loudness.count)).squareRoot()
    }
}
