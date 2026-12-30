import Foundation

/// Whether a take that Voice Lock left without a word was whispered.
///
/// Voice Lock compares voices, and a whisper is little like the voice in the lesson. Where
/// nobody taught it, Ramble hears nothing in a quiet room with one person in it. What is said
/// there without the Lock goes in where it is the only whisper in the take (`isTheOnlyOne`).
/// Otherwise it waits for a click, and the click is the person's word that it is theirs.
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
    /// Beside people who talk most of those words are theirs, so there it waits for a click.
    static func isTheOnlyOne(_ signs: VoiceLockWhisperSigns, aim: AimSigns?) -> Bool {
        aim?.soundsWhispered == true && (isOne(signs) || isTheHumOfTheRoom(signs) && !isACrowd(signs, aim: aim))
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
