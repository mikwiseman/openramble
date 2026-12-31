#!/usr/bin/env bash
#
# Makes the sounds that people read against in web/voices: songs with singing,
# a café, people talking, a brass band and geese. Each is cut, brought to one loudness and written
# as MP3 into web/voices/sounds. They are not committed: 20 MB.
# Whose they are and what allows us to use them: web/voices/sounds/SOURCES.md.
#
#   ./scripts/voices-sounds.sh
#
# Needs curl and ffmpeg.
#
set -euo pipefail

OUT="$(cd "$(dirname "$0")/.." && pwd)/web/voices/sounds"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

EVEN="acompressor=threshold=-26dB:ratio=3:attack=15:release=300,loudnorm=I=-16:TP=-1.5:LRA=5"
# People who read aloud pause: a long pause would leave the room without a voice.
BRISK="highpass=80,silenceremove=stop_periods=-1:stop_duration=0.45:stop_threshold=-38dB:stop_silence=0.25"

# make NAME ADDRESS START SECONDS READ KBIT FILTER: READ seconds of the source
# make SECONDS of sound.
make() {
  local name="$1" address="$2" start="$3" seconds="$4" read="$5" rate="$6" filter="$7"
  curl --fail --silent --show-error --location --retry 3 -o "$WORK/$name" "$address"
  ffmpeg -v error -y -ss "$start" -t "$read" -i "$WORK/$name" -map_metadata -1 -b:a "${rate}k" \
    -af "aformat=channel_layouts=mono,${filter:+$filter,}$EVEN,atrim=0:$seconds,afade=t=in:d=0.4,afade=t=out:st=$((seconds - 1)):d=1,aresample=44100" \
    "$OUT/$name.mp3"
  echo "$name"
}

ARCHIVE=https://archive.org/download
make song-1 "$ARCHIVE/josh-woodward-sandcastles/JoshWoodward-NewAgain.mp3" 0 186 186 96 "" &
make song-2 "$ARCHIVE/josh-woodward-sandcastles/JoshWoodward-LittleMissLovelyEyes.mp3" 0 219 219 96 "" &
make cafe https://cdn.freesound.org/previews/422/422097_1661766-hq.mp3 60 200 200 96 "" &
make talk-ru "$ARCHIVE/predlozhenie_1404_librivox/predlozhenie_01_chekhov.mp3" 60 200 280 80 "$BRISK" &
make talk-en "$ARCHIVE/importanceofbeingearnest_1311_librivox/importanceofbeingearnest_01_wilde_64kb.mp3" 90 200 280 80 "$BRISK" &
# The two who talk from the phone in the second half of the whisper round, for about five minutes.
make colleagues "$ARCHIVE/importanceofbeingearnest_1311_librivox/importanceofbeingearnest_01_wilde_64kb.mp3" 380 720 1000 64 "$BRISK" &
make band "$ARCHIVE/TheGladiator/TheGladiator.mp3" 6 150 150 80 "" &
# Geese honk now and then, and insects sing all the time. Only the honks stay, one close
# after the other. That is 24 seconds, so they come round again. The place where they stand
# can still be heard between them: the game takes silence for a loudspeaker that is off.
make goose https://cdn.freesound.org/previews/583/583856_3902754-hq.mp3 0 60 92 80 "highpass=200,silenceremove=stop_periods=-1:stop_duration=0.3:stop_threshold=-18dB:stop_silence=0.28,lowpass=5000,lowpass=5000,aresample=44100,aloop=loop=2:size=1200000" &
for job in $(jobs -p); do wait "$job"; done
