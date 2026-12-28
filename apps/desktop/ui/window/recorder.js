// The Record button's work: a recording of the microphone, which becomes a
// dictation, or one with this computer's sound, which becomes a recording with
// both sides. One runs at a time. The pages and the button read `recorder`, and
// hear of a change of its phase with everything else, as "recorder".

import { app, complain, invoke, listen, on, refresh, tell } from "./app.js";
import { noteOf } from "./live-rules.mjs";

/** A recording of the microphone alone ends by itself after so many seconds. */
export const LONGEST = 600;
/** Held for so long, the button is a key: it records until it is let go. */
const HELD = 400; // milliseconds

let elapsed = 0; // milliseconds before the last start
let started = 0;
let press = null;
let clock = null;
let chain = Promise.resolve();
/** The id of the recording with the computer's sound that runs, as the app names it. */
let running = null;
/** Number of each microphone-only recording, so Delete all clears only earlier results. */
let takes = 0;
let activeTake = 0;

export const recorder = {
  /** idle, starting, live, paused, or saving while the words are written. */
  phase: "idle",
  /** What is recorded: "voice", or "both" with this computer's sound. */
  kind: "voice",
  /** The dictation it goes on with. */
  continuing: null,
  /** When it began, in seconds since 1970. */
  startedAt: 0,
  /** Moments that were marked in it, in milliseconds. */
  flags: [],
  /** Whether this computer's sound arrives, or null where nobody asked for it or it is not known. */
  hearsComputer: null,
  /** The name of the microphone that hears it, or null while that is not known. */
  microphone: null,
  /**
   * What the last recording left to say, or null: `words` that History does not
   * keep, and `note`, the id of a sentence. This window is the only place for them.
   */
  left: null,
  /** Opens what was recorded: the window gives it. `(id | null) => void`. */
  ended: () => {},
  began: () => {},

  get isRunning() {
    return recorder.phase !== "idle";
  },
  get canStart() {
    return recorder.phase === "idle" && (app.model.ready || app.model.previousReady);
  },
  /** How long it is, in seconds. */
  seconds: () => (elapsed + (recorder.phase === "live" ? performance.now() - started : 0)) / 1000,
  /** How loud it is now, 0...1. */
  level: () => (recorder.phase === "live" ? invoke(recorder.kind === "both" ? "meeting_level" : "library_level").catch(() => 0) : Promise.resolve(0)),

  start(kind = "voice", { continuing = null } = {}) {
    if (!recorder.canStart) {
      if (recorder.phase === "idle") complain({ id: "voice.missing" });
      return;
    }
    if (kind === "voice") activeTake = (takes += 1);
    Object.assign(recorder, { kind, continuing, flags: [], left: null, hearsComputer: null, startedAt: Date.now() / 1000 });
    app.liveWords = "";
    elapsed = 0;
    recorder.began();
    run("starting", async () => {
      if (kind === "both") {
        const status = await invoke("start_meeting", { captureSystem: true });
        running = status.activeId;
        recorder.hearsComputer = status.systemAudioActive;
      } else await invoke("library_record", { action: "start", continuing: continuing?.id ?? null });
      begin();
    });
  },
  pause() {
    if (recorder.phase !== "live") return;
    elapsed = recorder.seconds() * 1000;
    // Shown at once: the app may still write what it heard.
    turn("paused");
    ask(() => (recorder.kind === "both" ? invoke("pause_meeting") : invoke("library_record", { action: "pause" })));
  },
  /** Stops hearing as soon as it can: a microphone that is still opening is closed once it is open. */
  stopHearing() {
    if (recorder.phase === "starting") ask(() => recorder.pause());
    else recorder.pause();
  },
  resume() {
    if (recorder.phase !== "paused") return;
    run("starting", async () => {
      if (recorder.kind === "both") {
        const { state, systemAudioActive } = await invoke("resume_meeting");
        // It has ended elsewhere, and there is nothing to go on with.
        if (state !== "recording") throw { id: "error.meeting", with: { detail: state } };
        recorder.hearsComputer = systemAudioActive;
      } else await invoke("library_record", { action: "start", continuing: recorder.continuing?.id ?? null });
      begin();
    });
  },
  /** Ends it and keeps it. */
  stop() {
    if (!["live", "paused"].includes(recorder.phase)) return;
    elapsed = recorder.seconds() * 1000;
    run("saving", async () => {
      if (recorder.kind === "both") {
        const { id } = await invoke("stop_meeting");
        await refresh.recordings();
        turn("idle");
        recorder.ended(id);
      } else {
        const take = activeTake;
        const taken = await invoke("library_record", { action: "finish" });
        const note = noteOf(taken);
        recorder.left = taken.unkept || note ? { take, words: taken.unkept ?? "", note } : null;
        const isNowhere = Boolean(taken.unkept) || taken.nothingToInsert;
        const before = new Set(app.history.map(({ id }) => id));
        const continued = recorder.continuing?.id;
        await refresh.history();
        const kept = app.history.find(({ id }) => !before.has(id)) ?? app.history.find(({ id }) => id === continued);
        turn("idle");
        recorder.ended(isNowhere ? null : (kept?.id ?? null));
      }
      recorder.continuing = null;
    }, "paused");
  },
  /** Throws it away. Only a recording of the microphone alone can be. */
  discard() {
    if (recorder.kind === "both" || !["live", "paused"].includes(recorder.phase)) return;
    run("saving", async () => {
      await invoke("library_record", { action: "discard" });
      recorder.continuing = null;
      turn("idle");
      recorder.ended(null);
    }, "paused");
  },
  /** Marks this moment. Gives back whether it could. */
  async flag() {
    const offsetMs = Math.max(0, Math.round(recorder.seconds() * 1000));
    try {
      if (recorder.kind === "both") await invoke("flag_meeting");
      else await invoke("add_moment_flag", { entryId: null, offsetMs, label: null });
    } catch (problem) {
      complain(problem);
      return false;
    }
    recorder.flags = [...recorder.flags, offsetMs];
    tell("recorder");
    return true;
  },
  /** What was left to say was read, or cleared when it is still `only`. */
  putAway(only = null) {
    if (!recorder.left) return;
    if (only && recorder.left !== only && (only.take == null || recorder.left.take !== only.take)) return;
    recorder.left = null;
    tell("recorder");
  },

  /** The button goes down: it starts, or goes on. */
  press(at) {
    if (recorder.phase === "paused") recorder.resume();
    else if (recorder.canStart) recorder.start();
    else return recorder.start(); // it says why it cannot
    press = at;
  },
  /** And comes up. Held, it was a key, and what was held for is said. */
  release(at, isCancelled = false) {
    if (press === null) return;
    const held = at - press;
    press = null;
    if (held >= HELD || isCancelled) recorder.stopHearing();
  },
};

function turn(phase) {
  recorder.phase = phase;
  clearInterval(clock);
  clock = phase === "live" && recorder.kind === "voice" ? setInterval(() => recorder.seconds() >= LONGEST && recorder.stop(), 500) : null;
  tell("recorder");
}
function begin(phase = "live") {
  started = performance.now();
  recorder.microphone = app.microphones.inUse;
  turn(phase);
  // Another one may be the system's own since the list was read.
  const at = started;
  refresh.microphones().then(() => {
    if (started !== at || recorder.microphone === app.microphones.inUse) return;
    recorder.microphone = app.microphones.inUse;
    tell("recorder");
  });
}
/** One thing after another: a pause that is asked for while the microphone opens waits for it. */
function ask(work) {
  chain = chain.then(work).catch(complain);
}
/** Shows `phase` while `work` is done. If it fails, `otherwise` stands. */
function run(phase, work, otherwise = recorder.phase === "paused" ? "paused" : "idle") {
  complain(null);
  if (phase === "starting") recorder.microphone = null;
  turn(phase);
  const failed = (problem) => {
    if (otherwise === "idle") recorder.continuing = null;
    turn(otherwise);
    complain(problem);
  };
  // The app has the last word on the other kind: one that could not be stopped
  // does not run any more, and the tray may have begun one behind this one.
  chain = chain.then(work).catch(failed).then(() => void follow());
}

/** The tray starts and stops a recording too, and one can run when the window opens. */
async function follow() {
  const status = await invoke("meeting_status").catch(() => null);
  if (!status || ["starting", "saving"].includes(recorder.phase)) return;
  const isPaused = status.state === "paused";
  const isRunning = isPaused || status.state === "recording";
  // In a pause the app hears neither side, which says nothing of this computer's sound.
  const hearsComputer = isPaused ? null : status.systemAudioActive;
  if (isRunning && !recorder.isRunning) {
    // What the last one left to say stays: it stands nowhere else.
    Object.assign(recorder, { kind: "both", flags: [], hearsComputer, startedAt: Date.now() / 1000 - status.elapsedSeconds });
    running = status.activeId;
    elapsed = status.elapsedSeconds * 1000;
    begin(isPaused ? "paused" : "live");
    recorder.began();
  } else if (isRunning && recorder.kind === "both") {
    if (isPaused || recorder.hearsComputer === hearsComputer) return;
    recorder.hearsComputer = hearsComputer;
    tell("recorder");
  } else if (!isRunning && recorder.isRunning && recorder.kind === "both") {
    await refresh.recordings();
    if (!["live", "paused"].includes(recorder.phase)) return;
    turn("idle");
    // One that could not be put into the list is not there yet.
    recorder.ended(app.recordings.some(({ id }) => id === running) ? running : null);
  }
}
listen("meetings-changed", follow);
// The microphone was unplugged. The app keeps what it heard, and closed it
// where nothing else is left to hear: the other side of a call goes on.
listen("microphone-lost", ({ isPaused, problem }) => {
  if (isPaused) recorder.stopHearing();
  complain(problem);
  // Another one hears when it goes on.
  refresh.microphones();
  refresh.microphone();
});
on((changed) => {
  if (changed.has("shown")) follow();
  // The window goes away: the red dot must not go on unseen. A recording with
  // the computer's sound is a call, and the tray shows it.
  if (changed.has("hidden")) {
    if (recorder.kind === "voice") recorder.stopHearing();
    recorder.left = null;
  }
});
addEventListener("blur", () => recorder.release(0, true));
export { follow as followTheTray };
