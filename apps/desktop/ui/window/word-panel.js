// One word of a dictation is put right where it stands: heard again, written as
// it should be, and, for a name, always written so. The Mac and the phones ask
// the same.

import { app } from "./app.js";
import { make } from "./dom.js";
import { pill, well } from "./controls.js";

/**
 * The panel for the word `heard`. `hear` plays it, or is null where there is no
 * sound. `isOrdinary` says whether people say it all the time, `save` hears how
 * it is written and whether always, `close` that nothing changes, and `step` the
 * way to the word before or after, for whoever has no pointer.
 */
export function wordPanel({ heard, hear, isOrdinary, save, close, step }) {
  const { say } = app;
  const field = well({ name: say.say("said.spelling"), value: heard, does: "fix", dir: "auto" });
  const always = make("input", { type: "checkbox", className: "switch", role: "switch", dataset: { does: "always" } });
  const done = pill({ label: say.label("said.save"), kind: "ink", does: "save-word", act: finish });
  const cancel = pill({ label: say.label("cancel"), kind: "quiet", does: "cancel-word", act: close });
  const was = make("small");
  say.into(was, "said.heardAs", { word: make("bdi", { dir: "auto" }, heard) });
  const node = make("div", { className: "menu fix", role: "dialog", "aria-label": say.say("said.fixWord") },
    make("div", { className: "fix-head" },
      hear && pill({ icon: "ic-play", title: say.say("said.hearWord"), does: "hear-word", act: hear }),
      make("div", {}, make("strong", {}, say.say("said.fixWord")), was)),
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
    const by = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (event.key === "Escape") close();
    else if (event.target !== field) return;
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
