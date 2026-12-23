// The reeds at the foot of a page that waits for a voice: a light breeze until
// the microphone opens, then the voice is the wind and the sun is up. As
// VoiceField and GrowingReeds on the Mac.
//
// There is one field for the whole window. A page borrows it while it is open:
// field.js listens to the colours of the page for as long as its canvas lives,
// so a new canvas for every visit would never be let go of.

import { grow } from "../field.js";
import { app } from "./app.js";
import { make } from "./dom.js";

let made = null;
function field() {
  if (made) return made;
  const calm = make("canvas", { className: "reeds" });
  const voice = make("canvas", { className: "reeds" });
  const node = make("div", { className: "reed-foot", "aria-hidden": "true" }, calm, voice);
  made = {
    node,
    calm: { canvas: calm, reeds: grow(calm, { size: "stage", seed: 7, hears: false }) },
    voice: { canvas: voice, reeds: grow(voice, { size: "stage", seed: 7 }) },
  };
  // A hand can stroke the reeds.
  let hand = null;
  node.addEventListener("pointermove", (event) => {
    const box = node.getBoundingClientRect();
    const x = app.say.direction === "rtl" ? box.right - event.clientX : event.clientX - box.left;
    const speed = hand ? ((x - hand.x) * 1000) / Math.max(8, event.timeStamp - hand.time) : 0;
    for (const { canvas, reeds } of [made.calm, made.voice]) if (!canvas.classList.contains("is-away")) reeds.brush(x, speed);
    hand = { x, time: event.timeStamp };
  });
  node.addEventListener("pointerleave", () => (hand = null));
  return made;
}

/** The field, for the page that is open. `close()` gives it back. */
export function reedFoot() {
  const { node, calm, voice } = field();
  let isVoice = false; // the voice has the field, until the page is left
  let isListening = false;
  let isLeft = false;
  let leaving = null;

  // While another window has the keyboard nobody looks at a breeze.
  const breathe = () => calm.reeds.phase(app.isFocused ? "listening" : "paused");
  voice.canvas.classList.add("is-away");
  calm.canvas.classList.remove("is-away");
  grown(1);
  // The colours of a canvas are known once it stands on the page.
  queueMicrotask(() => isLeft || isVoice || breathe());

  function grown(share) {
    const height = `${(share * 100).toFixed(1)}%`;
    if (calm.canvas.style.height !== height) calm.canvas.style.height = voice.canvas.style.height = height;
  }
  return {
    node,
    /** How much of its full height it has, 0...1. */
    grown,
    /** The microphone is open, or not any more. */
    listen(isOpen) {
      if (isOpen === isListening) return;
      isListening = isOpen;
      voice.reeds.phase(isOpen ? "listening" : "paused");
      if (isVoice) return;
      isVoice = true;
      voice.canvas.classList.remove("is-away");
      calm.canvas.classList.add("is-away");
      leaving = setTimeout(() => calm.reeds.clear(), 300); // it has faded out
    },
    /** How loud the voice is, 0...1. */
    level: (level) => voice.reeds.level(level),
    paint(changed) {
      if (changed.has("focus") && !isVoice) breathe();
    },
    close() {
      isLeft = true;
      clearTimeout(leaving);
      calm.reeds.clear();
      voice.reeds.clear();
      node.remove();
    },
  };
}
