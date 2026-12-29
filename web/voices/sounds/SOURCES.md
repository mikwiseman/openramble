# The sounds that people read against

They play in the room while somebody reads, so they end up in recordings that a
speech model is taught with, and that model is shipped. Every one of them may be
used for that. `scripts/voices-sounds.sh` makes the files from these sources:
cut, mixed down to one channel, and brought to one loudness.

| File | What it is | Whose | Licence |
|---|---|---|---|
| `song-1.mp3` | "New Again", a voice sings nearly all the time | Josh Woodward, album Sandcastles, [archive.org](https://archive.org/details/josh-woodward-sandcastles) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| `song-2.mp3` | "Little Miss Lovely Eyes", a voice sings most of the time | the same | CC BY 4.0 |
| `cafe.mp3` | A crowded restaurant | felix.blume, [Freesound 422097](https://freesound.org/people/felix.blume/sounds/422097/) | [CC0](https://creativecommons.org/publicdomain/zero/1.0/) |
| `talk-ru.mp3` | Four readers of a comedy by Anton Chekhov, in Russian | LibriVox, [archive.org](https://archive.org/details/predlozhenie_1404_librivox) | public domain |
| `talk-en.mp3` | Readers of "The Importance of Being Earnest", in English | LibriVox, [archive.org](https://archive.org/details/importanceofbeingearnest_1311_librivox) | public domain |
| `colleagues.mp3` | The same readers, twelve minutes from further on. It plays from a phone in the whisper round, which teaches nothing | the same | public domain |
| `band.mp3` | "The Gladiator" by John Philip Sousa, a brass band without a voice | United States Marine Band, 2006, [archive.org](https://archive.org/details/TheGladiator) | public domain: a work of the United States government |
| `goose.mp3` | Geese | mycompasstv, [Freesound 583856](https://freesound.org/people/mycompasstv/sounds/583856/) | [CC0](https://creativecommons.org/publicdomain/zero/1.0/) |

CC BY asks for the name: the play page shows it, and whoever ships a model that
was taught with these recordings names Josh Woodward with it.

Which song has a voice was measured against the same album without singing: in
"New Again" 98 of 100 half seconds hold a voice, in "Little Miss Lovely Eyes" 84.
