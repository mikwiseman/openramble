// The lesson in which Ramble learns one voice. It alone opens the microphone
// for that, and whoever starts it ends it: `stop()` is called when its page is
// left in any way, so the microphone never stays open. What follows from what
// was heard is decided in voice-rules.mjs.

import { app, complain, invoke, listen, refresh, tell } from "./app.js";
import { fresh, hear } from "./voice-rules.mjs";

export const lesson = {
  /** Where it stands: see `fresh` in voice-rules.mjs. */
  now: fresh(),
  /** The page that shows it gives this: something new was heard, and how loud it is. */
  heard: () => {},

  async start() {
    if (["starting", "listening"].includes(lesson.now.phase)) return;
    const mine = turn({ ...fresh(app.voiceLock), phase: "starting" });
    try {
      const status = await invoke("start_voice_lock_teaching");
      if (lesson.now !== mine) return;
      learn(status);
      turn({ ...fresh(status), phase: "listening" });
    } catch (problem) {
      if (lesson.now === mine) turn({ ...fresh(app.voiceLock), phase: "stopped", problem });
    }
  },
  /** Closes the microphone and forgets where the page was. What was learned so far is kept by the app. */
  stop() {
    const wasOpen = ["starting", "listening"].includes(lesson.now.phase);
    turn(fresh(app.voiceLock));
    if (!wasOpen) return;
    invoke("stop_voice_lock_teaching").catch(complain);
    // How much was learned: the next lesson goes on from there.
    refresh.voiceLock();
  },
};

function turn(next, level = 0) {
  lesson.now = next;
  lesson.heard(level);
  return next;
}
function learn(status) {
  if (!status) return;
  app.voiceLock = status;
  tell("voiceLock");
}

listen("voice-lock-teaching", (event) => {
  if (!event) return;
  // A voice that is known now is known, whether its page is still open or not.
  learn(event.status);
  if (!["starting", "listening"].includes(lesson.now.phase)) return;
  turn(hear(lesson.now, event, performance.now() / 1000), event.level);
});
