//! Turns the computer's own sound down while the person dictates. The same rule
//! as `QuieterSoundPolicy.swift`, which says why.

/// How much softer it gets, in decibels.
pub const DECIBELS: f64 = 15.0;
/// It is never turned down to nothing: this much is left above the softest.
const MARGIN: f64 = 6.0;
/// Less than this would be heard as a flicker and help nobody.
const LEAST: f64 = 6.0;

/// What the computer is playing, and how loud, as a dictation starts.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PlayingSound {
    /// It comes out of loudspeakers: not headphones and not a headset.
    pub is_aloud: bool,
    /// Another app is playing.
    pub is_playing: bool,
    /// Another app listens to a microphone: most likely a call, and the person
    /// needs to hear it.
    pub is_in_call: bool,
    /// In decibels, as the device itself counts them.
    pub volume: f64,
    /// The softest the device can be set to.
    pub softest: f64,
}

/// The volume for the time of the dictation, or `None` to leave it as it is.
pub fn volume_during(sound: &PlayingSound) -> Option<f64> {
    if !sound.is_playing || sound.is_in_call || !sound.is_aloud {
        return None;
    }
    let quieter = (sound.volume - DECIBELS).max(sound.softest + MARGIN);
    (sound.volume - quieter >= LEAST).then_some(quieter)
}

/// The same cases are in `QuieterSoundPolicyTests.swift`.
#[cfg(test)]
mod tests {
    use super::*;

    const SOUND: PlayingSound = PlayingSound {
        is_aloud: true,
        is_playing: true,
        is_in_call: false,
        volume: -10.0,
        softest: -63.5,
    };

    fn at(volume: f64) -> Option<f64> {
        volume_during(&PlayingSound { volume, ..SOUND })
    }

    #[test]
    fn sound_from_the_loudspeakers_goes_down() {
        assert_eq!(volume_during(&SOUND), Some(-25.0));
        assert_eq!(at(0.0), Some(-15.0));
    }

    #[test]
    fn only_sound_that_reaches_the_microphone_is_touched() {
        for sound in [
            PlayingSound {
                is_aloud: false,
                ..SOUND
            },
            PlayingSound {
                is_playing: false,
                ..SOUND
            },
        ] {
            assert_eq!(volume_during(&sound), None);
        }
    }

    #[test]
    fn a_call_is_never_turned_down() {
        let call = PlayingSound {
            is_in_call: true,
            ..SOUND
        };
        assert_eq!(volume_during(&call), None);
    }

    /// A soft sound goes down less, a very soft one not at all, and none to nothing.
    #[test]
    fn it_stays_above_the_softest() {
        assert_eq!(at(-40.0), Some(-55.0));
        assert_eq!(at(-51.5), Some(-57.5));
        assert_eq!(at(-52.0), None);
        assert_eq!(at(-63.5), None);
        // A device with little room between loud and soft.
        let narrow = PlayingSound {
            volume: 0.0,
            softest: -20.0,
            ..SOUND
        };
        assert_eq!(volume_during(&narrow), Some(-14.0));
    }

    #[test]
    fn it_is_never_turned_up() {
        for step in 0..=127 {
            let volume = -63.5 + f64::from(step) / 2.0;
            if let Some(quieter) = at(volume) {
                assert!(quieter < volume && quieter > -63.5);
            }
        }
    }
}
