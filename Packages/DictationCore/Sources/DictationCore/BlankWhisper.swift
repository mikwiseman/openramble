import Foundation

/// Whether a take that Voice Lock left without a word was whispered.
///
/// Voice Lock compares voices, and a whisper is little like the voice in the lesson. Where
/// nobody taught it, Ramble hears nothing in a quiet room with one person in it. What is said
/// there without the Lock goes in where it is the only whisper in the take (`isTheOnlyOne`), and
/// with one microphone also where the English model is sure of a sentence. Otherwise it stays in
/// History, and nobody is asked.
/// Whoever talks beside them has a pitch, and what a colleague says is never offered.
public enum BlankWhisper {
    /// So many seconds of a take are looked at, as many as for the offer of a lesson.
    static let mostSamples = VoiceOfferSignal.maximumAnalysisSamples
    /// How far the breath has to rise over the room. Nobody at all comes near it, and the
    /// reading without the Lock then has no words either.
    static let leastBreathRiseDB = VoiceLockGate.defaultMinSecondTryBreathRiseDB

    /// - Parameter samples: the take as it was recorded, 16 kHz mono.
    static func signs(of samples: [Float]) -> VoiceLockWhisperSigns {
        VoiceLockGate.lessonSigns(samples: samples.count > mostSamples ? Array(samples.prefix(mostSamples)) : samples)
    }

    static func isOne(_ signs: VoiceLockWhisperSigns) -> Bool {
        guard let pitch = signs.pitch, pitch.isFinite else { return false }
        return pitch < VoiceLockGate.defaultMostPitchOfAWhisper && signs.breathRiseDB >= leastBreathRiseDB
    }

    public static func isOne(_ samples: [Float]) -> Bool { isOne(signs(of: samples)) }

    /// Whether what an ear wrote there is the one whisper in the take: the small network heard somebody whisper,
    /// and nobody talks beside them. Then it goes in without a question, also where nobody knows whose it is.
    /// Beside people who talk most of those words are theirs, so there more has to speak for the person.
    static func isTheOnlyOne(_ signs: VoiceLockWhisperSigns, aim: AimSigns?) -> Bool {
        aim?.soundsWhispered == true && (isOne(signs) || isTheHumOfTheRoom(signs) && !isACrowd(signs, aim: aim))
    }

    /// So much more of a pitch than the quiet part of a take its loud part has where somebody talks in it. A whisper has
    /// hardly more, also beside softer colleagues.
    static let leastPitchOfAVoiceOverTheRoom = 0.3

    /// Whether there may be a voice in a take that has no pitch as a whole. The English model hears its words as well as
    /// whispered ones, so how sure it is says nothing there.
    static func mayHoldAVoice(_ signs: VoiceLockWhisperSigns) -> Bool {
        signs.pitchOverRoom.map { $0 >= leastPitchOfAVoiceOverTheRoom } ?? false
    }

    /// So little like the voice in the lesson is a colleague's whisper. The person's own is more like it, though far too
    /// little for Voice Lock.
    static let leastLikeness: Float = 0.1

    /// Whether somebody else whispered, as far as a lesson with the ordinary voice can tell. Where the whisper was taught
    /// as well, it is asked instead (`WhisperMode`).
    static func isSomebodyElses(_ voice: LeadingEarSource.Voice?) -> Bool {
        guard let voice, voice.whisperSteps.isEmpty, let likeness = voice.spokenWholeSimilarity else { return false }
        return likeness < leastLikeness
    }

    /// The same question where the sound itself doesn't say that anybody whispered. Then it has to be known.
    static func isLikeThePerson(_ voice: LeadingEarSource.Voice?) -> Bool {
        voice?.spokenWholeSimilarity.map { $0 >= leastLikeness } ?? false
    }

    /// From here on a take that nobody can place is more likely the person's than a colleague's.
    static let leastLikenessToGoIn: Float = 0.15

    /// Whether the words of such a take go in, with "Only me" on. Nobody is asked: they go in, and one click takes them
    /// back, or they stay in History. A colleague's words in the text are worse than a whisper that has to be looked up,
    /// so where the network is sure that nobody sat there, or somebody spoke aloud whom Voice Lock doesn't know, they
    /// stay out. Where nobody can compare the voice, or one microphone heard it all, only the one whisper in the take
    /// goes in.
    static func isProbablyThePerson(_ signs: VoiceLockWhisperSigns, aim: AimSigns, voice: LeadingEarSource.Voice?) -> Bool {
        guard !aim.isOfOneMicrophone, let likeness = voice?.spokenWholeSimilarity else {
            return isTheOnlyOne(signs, aim: aim) && !isSomebodyElses(voice)
        }
        return likeness >= leastLikenessToGoIn && !aim.isSurelyNobody && (aim.soundsWhispered || !mayHoldAVoice(signs))
    }

    /// Whether the person may have spoken softly: a whisper that hardly rises over the room, or one with a little voice
    /// in it. Neither is a whisper by its sound, and Voice Lock doesn't know it from the lesson either. So the network
    /// and the Lock both doubt it, and two doubts are no proof that it was somebody else. Only three microphones can
    /// tell where a voice came from, and louder ones are Voice Lock's to judge.
    static func mayBeASoftVoice(aim: AimSigns?, isSoft: Bool) -> Bool {
        guard isSoft, let aim, !aim.isOfOneMicrophone else { return false }
        return !aim.isSurelyNobody
    }

    /// Whether the pitch that looks like the room's own is that of people. Four or eight who talk at once leave no more
    /// quiet between their words than a fan does, and only the network hears that the whisper has company.
    static func isACrowd(_ signs: VoiceLockWhisperSigns, aim: AimSigns?) -> Bool {
        guard let aim, isTheHumOfTheRoom(signs) else { return false }
        return aim.whisperBeside >= aim.whisperAlone
    }

    /// Whether somebody talked in a take without words, whom Voice Lock then refused. Without
    /// a voice nothing was compared, and "Your voice wasn't heard" would be a guess.
    static func isAVoice(_ signs: VoiceLockWhisperSigns) -> Bool {
        guard let pitch = signs.pitch, pitch.isFinite else { return false }
        return pitch >= VoiceLockGate.defaultMostPitchOfAWhisper && !isTheHumOfTheRoom(signs)
            && signs.breathRiseDB >= VoiceLockGate.defaultMinWhisperBreathRiseDB
    }

    public static func isAVoice(_ samples: [Float]) -> Bool { isAVoice(signs(of: samples)) }

    /// Whoever talks without a pause leaves no quiet part to compare with. They stand further
    /// than this over what is there, and a whisper that is lost in the hum stands far less.
    static let mostOverRoomInTheHumDB = 6.0

    /// Whether the pitch in the take is that of a fan or the mains: the loud part has no more of
    /// it than the quiet one. A whisper in such a room was called somebody else's voice.
    static func isTheHumOfTheRoom(_ signs: VoiceLockWhisperSigns) -> Bool {
        guard let more = signs.pitchOverRoom, let over = signs.overRoomDB, over.isFinite else { return false }
        return more <= 0 && over < mostOverRoomInTheHumDB
    }

    /// With less than this over the room, and no pitch, nobody was loud enough to be heard:
    /// lips without a sound had 1.8 dB at a MacBook, an even room has 0.6. People who talk in
    /// a loud room have a pitch, whoever of them it is.
    static let leastOverRoomDB = 3.0

    /// Whether the take holds only the room.
    static func isOnlyTheRoom(_ signs: VoiceLockWhisperSigns) -> Bool {
        guard let pitch = signs.pitch, pitch.isFinite, let over = signs.overRoomDB, over.isFinite else { return false }
        return pitch < VoiceLockGate.defaultMostPitchOfAWhisper && over < leastOverRoomDB
    }
}
