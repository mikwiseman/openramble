// The dictation key in the sentence of Home. Held with the mouse it does what
// the red button does when it is held, so a person can try it. A click, or
// Space and Enter, opens the keys to choose from. It goes down when the real
// key does: the page says so with `setDown`.

import { app, setHotkey } from "./app.js";
import { openMenu } from "./controls.js";
import { make } from "./dom.js";
import { capital, capPress, HOLD, isTaking } from "./home-rules.mjs";
import { recorder } from "./recorder.js";

const KEYS = ["rightControl", "rightAlt", "rightShift", "leftControl"];

/** `name` is how the key is called at its place in the sentence. */
export function homeKey(name) {
  const { say } = app;
  const about = say.label("dictating.key");
  const node = make("button", { type: "button", className: "home-key", title: about, "aria-label": `${about}: ${name}`, "aria-haspopup": "menu", "aria-expanded": "false", dataset: { does: "key" } }, name);
  const press = capPress();
  let isDown = false; // the real one
  let wait = null;
  let isClick = false;
  let pointer = null;
  const show = () => node.classList.toggle("is-down", isDown || press.isDown);

  function choose() {
    openMenu(node, KEYS.map((id) => ({ label: capital(say.say(`key.${id}`), say.locale), isChosen: id === app.hotkey?.id, does: `key-${id}`, act: () => id !== app.hotkey?.id && setHotkey(id) })), { name: about });
  }
  function hold() {
    if (press.heldLongEnough() !== "start") return;
    // The recording has a page of its own, and this key leaves with Home. The
    // pointer stays with the window, so that letting go is heard all the same.
    try {
      document.body.setPointerCapture(pointer);
    } catch {}
    recorder.press(0);
  }
  function up(event) {
    if (event.pointerId !== pointer && event.type !== "blur") return;
    const act = event.type === "pointerup" ? press.up() : press.gone();
    isClick = act === "choose";
    end();
    // Held is held here, however short: a click on the key is something else.
    if (act === "stop") recorder.release(event.timeStamp, true);
  }
  const ends = ["pointerup", "pointercancel", "blur"];
  function end() {
    clearTimeout(wait);
    pointer = null;
    for (const name of ends) removeEventListener(name, up);
    show();
  }
  node.addEventListener("pointerdown", (event) => {
    if (!event.isPrimary || event.button !== 0) return;
    isClick = false;
    pointer = event.pointerId;
    press.down(isTaking(app.phase) || !["idle", "paused"].includes(recorder.phase));
    wait = setTimeout(hold, HOLD);
    for (const name of ends) addEventListener(name, up);
    show();
  });
  node.addEventListener("click", (event) => {
    if (event.detail === 0 || isClick) choose();
    isClick = false;
  });

  return {
    node,
    setDown(next) {
      isDown = next;
      show();
    },
    /** The page is left. A key that is held goes on until it is let go. */
    close() {
      if (press.isTalking) return;
      press.gone();
      end();
    },
  };
}
