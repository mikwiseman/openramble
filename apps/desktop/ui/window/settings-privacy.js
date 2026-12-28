// The rows of Settings about what is kept and who may see it.

import { app, attempt, refresh, setPreference } from "./app.js";
import { ask, choiceWord, pill, settingRow } from "./controls.js";
import { devicesRow } from "./devices-panel.js";
import { recorder } from "./recorder.js";
import { KEEP, asksBefore } from "./settings-rules.mjs";
import { drawnRow, fact, turnRow } from "./settings-rows.js";
import { sound } from "./sound.js";

function keep() {
  return drawnRow(() => [app.preferences.keepDictations], () => {
    const title = app.say.label("settings.keep");
    const name = (id) => app.say.label(`privacy.keep.${id}`);
    async function set(retention) {
      const isNever = retention === "never";
      if (isNever && app.history.some(({ id }) => id === sound.id)) sound.letGo();
      const earlier = isNever ? recorder.left : null;
      const worked = await setPreference("set_keep_dictations", { retention });
      if (worked && earlier) recorder.putAway(earlier);
      if (isNever) await refresh.history();
      return worked;
    }
    function choose(retention) {
      // A choice that would delete something waits for an answer.
      if (!asksBefore(retention, app.preferences.keepDictations, app.history, Date.now() / 1000)) return set(retention);
      const isNever = retention === "never";
      ask(word, {
        title: app.say.say(isNever ? "settings.deleteAllTitle" : "settings.keepLessTitle"),
        text: isNever ? app.say.say("settings.keepNothing") : app.say.say("settings.keepLess", { time: name(retention) }),
        yes: app.say.label("history.delete"), isDanger: true, act: () => set(retention),
      });
    }
    const word = choiceWord({ name: title, does: "keep", options: KEEP.map((id) => ({ id, label: name(id) })), choice: app.preferences.keepDictations, choose });
    return settingRow({ id: "keep", title, control: word });
  });
}

const cover = () =>
  turnRow({
    id: "cover", title: "settings.cover",
    isOn: () => Boolean(app.preferences.coverHistory), turn: (enabled) => setPreference("set_cover_history", { enabled }),
  });

function everything() {
  async function clear() {
    if (app.history.some(({ id }) => id === sound.id)) sound.letGo();
    const earlier = recorder.left;
    const worked = await attempt("clear_history");
    if (worked && earlier) recorder.putAway(earlier);
    await refresh.history();
    row.paint();
    // The button went with the dictations, and the keyboard goes on from the row above.
    if (document.activeElement === document.body) document.querySelector('[data-does="keep"]')?.focus({ preventScroll: true });
  }
  const row = drawnRow(() => [app.history.length], () => {
    const title = app.say.label("settings.everything");
    if (!app.history.length) return settingRow({ id: "everything", title, control: fact(app.say.label("settings.noDictations")) });
    return settingRow({
      id: "everything", title, hint: app.say.count("settings.count", app.history.length),
      control: pill({
        label: app.say.say("settings.deleteAll"), "aria-label": `${app.say.label("settings.deleteAll")}: ${title}`, does: "everything", isDanger: true,
        act: (button) => ask(button, {
          title: app.say.say("settings.deleteAllTitle"), text: app.say.say("history.deleteAllWarning"), yes: app.say.label("history.deleteAll"), isDanger: true, act: clear,
        }),
      }),
    });
  });
  return row;
}

export const privacyRows = { keep, cover, everything, devices: devicesRow };
