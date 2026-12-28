/// A take in which others talk near the microphone and the person says nothing: a
/// press by mistake, or a thought that didn't come. Voice Lock lets quiet voices
/// through, because the person may be quiet, too, and so words of colleagues were
/// written in 12 of 86 such takes.
///
/// Nobody of theirs is in it when the quarter that is most like the person
/// (`PersonsQuarter`) is hardly like them AND far softer than they were in their
/// lesson. Neither is enough: beside a louder stranger the person is hardly like
/// themselves, but never that soft; and their whisper is that soft, but like them.
/// With this 4 of the 86 kept words, and of 215 whispers beside colleagues, 86 soft
/// and 167 difficult ordinary takes none was left out.
///
/// It takes a person's words away, so it is asked only where their own loudness is known
/// for this very microphone, turned up as it is: from their lesson
/// (`VoiceLockProfile.lessonLoudness`) or from what they dictate (`UsualVoice`).
public enum OthersOnly {
    /// Under so much likeness to both marks the quarter is nobody in particular.
    public static let mostLikeness: Double = 0.22
    /// The same with the ordinary mark alone, for English words. It doesn't know a
    /// whisper well: some come out lower. Those have no English words anyway, but may
    /// have Russian ones.
    public static let mostLikenessUntaught: Double = 0.18
    /// At least so many decibels softer than the person speaks the quarter is.
    public static let leastSofter: Double = 12
    /// With less than 4 s of voices nobody can be told apart.
    public static let leastVoicedSteps = 50

    /// - Parameters:
    ///   - voice: what the Lock knows of `samples`.
    ///   - samples: the sound as it was recorded, 16 kHz.
    ///   - own: how loud the person speaks here, in dBFS.
    ///   - isEnglish: whether English words were heard.
    public static func holds(
        _ voice: LeadingEarSource.Voice, samples: [Float], own: Double, isEnglish: Bool
    ) -> Bool {
        let both = voice.whisperSteps, likeness: [Float], voiced: Int, border: Double
        if !both.isEmpty {
            likeness = both.map { max($0.spokenLong, $0.whisperedLong) }
            voiced = both.count { $0.isVoiced }
            border = mostLikeness
        } else {
            guard isEnglish else { return false }
            let rows = stride(from: 0, to: voice.lock.count - 3, by: 4)
            likeness = rows.map { voice.lock[$0 + 1] }
            voiced = rows.count { voice.lock[$0 + 3] > 0 }
            border = mostLikenessUntaught
        }
        guard own.isFinite, voiced >= leastVoicedSteps, likeness.allSatisfy(\.isFinite),
              let person = PersonsQuarter.likeness(of: likeness), person < border else { return false }

        return PersonsQuarter.loudness(of: samples, by: likeness).map { $0 <= own - leastSofter } ?? false
    }
}
