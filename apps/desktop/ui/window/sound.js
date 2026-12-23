// The one voice that is heard: a dictation or a recording that plays. The sound
// comes from the app's own side; this only says where, and knows where it is.
// It moves twenty times a second, so it is not told with everything else: only
// who draws it listens, with `sound.on`.

import { app, complain, invoke, listen } from "./app.js";
import { isRecording, lengthOf } from "./list-index.mjs";

const listeners = new Set();
const moved = () => {
  for (const then of [...listeners]) then(sound);
};

export const sound = {
  /** What plays or was stopped, and where it is in seconds. */
  id: null,
  at: 0,
  level: 0,
  isPlaying: false,

  /** Calls `then` when it moves, until what it gives is called. */
  on(then) {
    listeners.add(then);
    return () => listeners.delete(then);
  },

  /** Where `id` is, or null while it is at rest at its start. */
  heard: (id) => (id === sound.id && (sound.isPlaying || sound.at > 0) ? sound.at : null),

  /**
   * Plays the row of a dictation or a recording from `at`, in seconds, or on
   * from where it was. `share`, 0...1, stands for a place in the words of a
   * dictation, and the app begins a moment before it.
   */
  async play(row, at = null, share = null) {
    if (sound.id !== row.id) Object.assign(sound, { id: row.id, at: 0 });
    const length = lengthOf(row);
    const from = at ?? (length && sound.at >= length ? 0 : sound.at);
    // Before it is asked: speakers that give up at once say so before the answer.
    Object.assign(sound, { at: length ? Math.min(Math.max(0, from), length) : Math.max(0, from), isPlaying: true });
    moved();
    try {
      if (isRecording(row)) await invoke("play_recording", { id: row.id, from: sound.at });
      else await invoke("play_dictation", { id: row.id, from: sound.at, share });
      complain(null);
    } catch (problem) {
      sound.isPlaying = false;
      complain(problem);
      moved();
    }
  },
  pause() {
    if (sound.isPlaying) invoke("pause_recording");
  },
  toggle(row) {
    if (sound.id === row.id && sound.isPlaying) sound.pause();
    else sound.play(row);
  },
  /** Goes to a place without playing from there. */
  seek(row, at) {
    if (sound.id === row.id && sound.isPlaying) return sound.play(row, at);
    if (sound.id !== row.id) sound.pause();
    Object.assign(sound, { id: row.id, at, isPlaying: false });
    moved();
  },
  /** Stops, and forgets where it was. */
  letGo() {
    sound.pause();
    Object.assign(sound, { id: null, at: 0, level: 0, isPlaying: false });
    moved();
  },
};

listen("recording-plays", ({ id, at, level, playing, ended }) => {
  if (id !== sound.id) return;
  Object.assign(sound, { at: ended ? 0 : at, level: level ?? 0, isPlaying: playing });
  moved();
});

// How the voice of each thing looks as a line: its loudness from the first
// moment to the last, `{ seconds, wind }`, measured once. See ui/line.js.
const voices = new Map();
/** Loudness from 0 to 100 as half decibels below the loudest, which a line is drawn from. */
const windOf = (slices) => slices.map((one) => (one > 0 ? Math.min(255, Math.round(-40 * Math.log10(one / 100))) : 255));

export function voiceOf(row) {
  if (!voices.has(row.id)) {
    const asked = isRecording(row)
      ? invoke("recording_loudness", { id: row.id }).then((slices) => ({ seconds: row.duration, wind: slices.some((one) => one > 0) ? windOf(slices) : [] }))
      : invoke("voice_of", { id: row.id });
    // What could not be measured is asked again the next time.
    voices.set(row.id, asked.catch(() => (voices.delete(row.id), { seconds: 0, wind: [] })));
  }
  return voices.get(row.id);
}
/** A dictation that was continued sounds another way now. */
export const forgetVoice = (id) => voices.delete(id);

/** Whether there is a sound of it to play. */
export const hasSound = (row) => (isRecording(row) ? row.duration > 0 : row.hasAudio !== false);
export const isCovered = () => Boolean(app.preferences.coverHistory);
