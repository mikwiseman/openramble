/// An optional refinement of *already accepted*, locked, whispered English.
/// A missing or uncertain camera can never withdraw the audio answer.
enum EnglishWhisperGate {
    static func eligible(
        _ voice: LeadingEarSource.Voice, score: Float?, border: Float, faceSteps: Int
    ) -> Bool {
        guard faceSteps >= EnglishEyesRule.minimumFaceSteps, let score, score.isFinite,
              border.isFinite, border > 0, EnglishEyesRule.belief(score, border: border) == .believed,
              voice.mark.count == 256, voice.mark.allSatisfy(\.isFinite), voice.mark.contains(where: { $0 != 0 }),
              !voice.whisperSteps.isEmpty, voice.lock.count == voice.whisperSteps.count * 4,
              voice.lock.allSatisfy(\.isFinite),
              voice.whisperSteps.allSatisfy({ $0.spokenLong.isFinite && $0.whisperedLong.isFinite && $0.loudness.isFinite }),
              TaughtEnglish.hearsOthers(voice) else { return false }
        return WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive
    }

    static func allows(_ proposed: String?, over audio: String, seconds: Double) -> Bool {
        guard seconds.isFinite, let proposed, proposed != audio,
              SecondEar.isLatinText(audio), SecondEar.isLatinText(proposed),
              EnglishEyesRule.says(audio, seconds: seconds), EnglishEyesRule.says(proposed, seconds: seconds)
        else { return false }
        let heard = WhisperMode.wordCount(of: audio), seen = WhisperMode.wordCount(of: proposed)
        return heard > 0 && seen * 2 >= heard && seen <= heard * 2
    }
}
