// The dictation key can be another one: from a menu, or where a Wayland desktop
// gives the keys, in a window of that desktop.

import { app, askDesktop, setHotkey } from "./app.js";
import { pill } from "./controls.js";
import { KEYS } from "./settings-rules.mjs";

/** What the dictation key can be instead. Where a desktop gives the keys, others are chosen in its own window. */
export const keyItems = () =>
  app.hotkey.id === "desktop"
    ? [{ label: app.say.label("key.others"), does: "key-others", act: () => askDesktop(true) }]
    : KEYS.map((id) => ({ label: app.say.say(`key.${id}`), isChosen: id === app.hotkey.id, does: `key-${id}`, act: () => id !== app.hotkey.id && setHotkey(id) }));

/** Has the desktop ask. Its windows stand in front of this one until they are answered. */
export const askPill = () =>
  pill({
    label: app.say.label("setup.allow"), kind: "ink", does: "ask-desktop",
    async act(button) {
      button.disabled = true;
      await askDesktop();
      button.disabled = false;
    },
  });
