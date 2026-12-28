// One word of a dictation is put right where it stands: heard again, written as
// it should be, and, for a name, always written so. The Mac and the phones ask
// the same.

import { app } from "./app.js";
import { make } from "./dom.js";
import { isActionKey } from "./keys.mjs";
import { pill, well } from "./controls.js";

/**
 * The panel for the word `heard`. `hear` plays it, or is null where there is no
 * sound. `isOrdinary` says whether people say it all the time, `save` hears how
 * it is written and whether always, `close` that nothing changes, and `step` the
 * way to the word before or after, for whoever has no pointer.
 */
let panels = 0;

export function wordPanel({ heard, hear, isOrdinary, save, close, step }) {
  const { say } = app;
  const panelId = (panels += 1);
  const titleId = `fix-title-${panelId}`;
  const descId = `fix-was-${panelId}`;
  const field = well({ name: say.say("said.spelling"), value: heard, does: "fix", dir: "auto" });
  const always = make("input", { type: "checkbox", className: "switch", role: "switch", dataset: { does: "always" } });
  const done = pill({ label: say.label("said.save"), kind: "ink", does: "save-word", act: finish });
  const cancel = pill({ label: say.label("cancel"), kind: "quiet", does: "cancel-word", act: close });
  const was = make("small", { id: descId });
  say.into(was, "said.heardAs", { word: make("bdi", { dir: "auto" }, heard) });
  const node = make("div", { className: "menu fix", role: "dialog", "aria-modal": "true", "aria-labelledby": titleId, "aria-describedby": descId },
    make("div", { className: "fix-head" },
      hear && pill({ icon: "ic-play", title: say.say("said.hearWord"), does: "hear-word", act: hear }),
      make("div", {}, make("h2", { id: titleId }, say.say("said.fixWord")), was)),
    field,
    make("label", {}, make("span", {}, say.say("terms.always")), always),
    make("div", { className: "fix-foot" }, cancel, done));

  // Only a word nobody says otherwise starts out as a rule, and only until the
  // person decides. `WordFix.teachesByDefault` on the Mac.
  let teaches = false;
  let isDecided = false;
  let isSaving = false;
  const written = () => field.value.trim();
  const isChanged = () => Boolean(written()) && written() !== heard;
  function paint() {
    done.disabled = isSaving || !isChanged();
    if (!isDecided) always.checked = teaches && isChanged();
  }
  isOrdinary(heard).then((ordinary) => {
    teaches = !ordinary;
    paint();
  }, () => {});
  paint();

  async function finish() {
    if (isSaving || !isChanged()) return;
    isSaving = true; // once, however often it is pressed
    paint();
    await save(written(), always.checked);
    isSaving = false;
    paint();
  }
  field.addEventListener("input", paint);
  always.addEventListener("change", () => (isDecided = true));
  node.addEventListener("keydown", (event) => {
    // Ctrl and Enter save too, as in other windows that are filled in.
    if (!isActionKey(event) || (event.ctrlKey && event.key !== "Enter")) return;
    const by = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (event.key === "Escape") close();
    else if (event.key === "Tab") {
      const stops = [...node.querySelectorAll("button:not(:disabled), input:not(:disabled)")];
      if (stops.length) {
        const at = stops.indexOf(document.activeElement);
        const next = event.shiftKey ? (at <= 0 ? stops.length - 1 : at - 1) : (at < 0 || at >= stops.length - 1 ? 0 : at + 1);
        stops[next].focus({ preventScroll: true });
      }
    } else if (event.target !== field) return;
    else if (event.key === "Enter") finish();
    else if (by && !isChanged()) step(by); // what is typed is not lost to an arrow
    else return;
    event.preventDefault();
    event.stopPropagation();
  });
  return {
    node,
    isChanged,
    land() {
      field.focus({ preventScroll: true });
      field.select();
    },
  };
}
