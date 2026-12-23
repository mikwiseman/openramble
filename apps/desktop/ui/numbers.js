// The page of numbers: what a person has dictated, as a field with one reed for
// every day. Moving through the field reads the days out. Beside the facts stands
// the picture of a year.

import { growDays } from "./field.js";
import { dayBefore } from "./l10n.mjs";
import { showPicture } from "./picture.js";

/**
 * Puts the numbers on `dialog` and opens it. `say` is the language of the page,
 * and `save` keeps the picture of the year: it gives back what went wrong.
 * The keys read out the days at once; opened `byHand`, no ring is around them.
 */
export function openNumbers(dialog, numbers, say, save, byHand) {
  const part = (name) => dialog.querySelector(`[data-part="${name}"]`);
  const { days, today } = numbers;
  const last = days.length - 1;
  const field = part("field");
  const canvas = field.querySelector("canvas");
  dialog.showModal();
  if (byHand) dialog.focus();
  const grown = growDays(canvas, days);
  let chosen = null;

  /** "128,430 words", with the number large. */
  function count(words) {
    const [before, after] = say.count("stats.words", words, { n: "\u0000" }).split("\u0000");
    const number = document.createElement("strong");
    number.textContent = after === undefined ? "" : say.number(words);
    part("count").replaceChildren(before, number, after ?? "");
  }
  /** Reads out one day, or, without one, everything. */
  function read(day) {
    chosen = day;
    const words = day === null ? numbers.words : days[day];
    count(words);
    part("title").textContent = day === null ? say.label("stats.title") : say.day(dayBefore(today, last - day), "long");
    grown.choose(day ?? last);
    const spoken = day ?? last;
    field.setAttribute("aria-valuenow", spoken);
    field.setAttribute("aria-valuetext", `${say.day(dayBefore(today, last - spoken), "long")}, ${say.count("stats.words", days[spoken])}`);
  }

  let hand = null;
  function onMove(event) {
    const box = field.getBoundingClientRect();
    const along = (event.clientX - box.left) / box.width;
    const across = Math.min(0.9999, Math.max(0, say.direction === "rtl" ? 1 - along : along));
    const x = across * box.width;
    if (hand) grown.brush(x, ((x - hand.x) * 1000) / Math.max(8, event.timeStamp - hand.time));
    hand = { x, time: event.timeStamp };
    const day = Math.floor(across * days.length);
    if (day !== chosen) read(day);
  }
  function onLeave() {
    hand = null;
    if (!field.matches(":focus-visible")) read(null);
  }
  function onKey(event) {
    const forward = say.direction === "rtl" ? "ArrowLeft" : "ArrowRight";
    const back = say.direction === "rtl" ? "ArrowRight" : "ArrowLeft";
    const from = chosen ?? last;
    const to = { [forward]: from + 1, [back]: from - 1, PageUp: from + 7, PageDown: from - 7, Home: 0, End: last }[event.key];
    if (to === undefined) return;
    event.preventDefault();
    read(Math.min(last, Math.max(0, to)));
  }
  const onBlur = () => read(null);
  const listeners = { pointerdown: onMove, pointermove: onMove, pointerleave: onLeave, keydown: onKey, blur: onBlur };
  for (const [name, listener] of Object.entries(listeners)) field.addEventListener(name, listener);

  field.setAttribute("aria-label", say.label("stats.title"));
  field.setAttribute("aria-valuemin", 0);
  field.setAttribute("aria-valuemax", last);
  part("from").textContent = say.day(dayBefore(today, last), "short");
  part("today").textContent = say.today();
  part("saved").textContent = say.minutes(numbers.minutesSaved);
  part("speed").textContent = say.number(Math.round(numbers.wordsPerMinute));
  part("row").textContent = say.number(numbers.daysInARow);
  part("note").textContent = `${say.say("stats.typing", { n: say.number(TYPING) })} ${say.say("stats.note")}`;
  read(null);
  const removePicture = showPicture(dialog, numbers, say, save);

  dialog.addEventListener("close", () => {
    grown.clear();
    removePicture();
    for (const [name, listener] of Object.entries(listeners)) field.removeEventListener(name, listener);
  }, { once: true });
}

/** Words a minute that people type on average (`TYPING_WORDS_PER_MINUTE` in ramble-history). */
const TYPING = 53;
