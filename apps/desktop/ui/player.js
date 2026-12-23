// An opened recording can be heard: a button, the recording as reeds, and the
// time. A press on the field or on a word plays from there. The sound comes from
// the app's own side; this only says where, and draws where it is.

import { growDays } from "./field.js";
import { momentOfWord } from "./moments.mjs";

const PLAY = "M8 5.6v12.8a.9.9 0 0 0 1.37.77l10.4-6.4a.9.9 0 0 0 0-1.54L9.37 4.83A.9.9 0 0 0 8 5.6z";
const PAUSE = "M8 5h2.6v14H8zM13.4 5H16v14h-2.6z";
const calm = matchMedia("(prefers-reduced-motion: reduce)");

const made = (name, className, inside = []) => {
  const element = document.createElement(name);
  element.className = className;
  element.append(...inside);
  return element;
};

/** Where in `text` a press at `event` fell, or nothing when it fell beside it. */
export function letterAt(text, event) {
  const place = document.caretPositionFromPoint?.(event.clientX, event.clientY);
  const range = place ? null : document.caretRangeFromPoint?.(event.clientX, event.clientY);
  const [node, offset] = place ? [place.offsetNode, place.offset] : [range?.startContainer, range?.startOffset];
  if (!node || !text.contains(node)) return null;
  const before = document.createRange();
  before.setStart(text, 0);
  before.setEnd(node, offset);
  return before.toString().length;
}

/** A button that plays, and stops while it plays. `paint` draws which of the two it does. */
export function playButton(say) {
  const glyph = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
  glyph.setAttribute("viewBox", "0 0 24 24");
  glyph.setAttribute("aria-hidden", "true");
  glyph.append(path);
  const button = made("button", "ibtn", [glyph]);
  button.type = "button";
  button.dataset.does = "play";
  let drawn = null;
  const paint = (isPlaying) => {
    if (isPlaying === drawn) return;
    drawn = isPlaying;
    path.setAttribute("d", isPlaying ? PAUSE : PLAY);
    button.title = say.say(isPlaying ? "page.pause" : "page.play");
    button.setAttribute("aria-label", button.title);
  };
  paint(false);
  return { button, paint };
}

/**
 * The player of the recording `id`, `seconds` long. `say` is the language of
 * the page, `clock` writes a time, `invoke` asks the app, and `failed` hears why
 * it does not play.
 */
export function recordingPlayer({ id, seconds, say, clock, invoke, failed }) {
  const mirrored = say.direction === "rtl";
  const { button, paint: paintButton } = playButton(say);
  const canvas = document.createElement("canvas");
  const field = made("div", "player-field", [canvas]);
  field.dataset.does = "seek";
  field.hidden = true;
  const time = made("span", "t-meta player-time");
  const node = made("div", "player", [button, field, time]);

  let loudness = null;
  let reeds = null;
  let lines = [];
  let line = null;
  let isPlaying = false;
  let heard = 0;
  // The moment under the hand, or nothing.
  let shown = null;
  let hand = null;

  const partOf = (at) => (seconds ? Math.min(1, at / seconds) : 0);
  const sliceOf = (at) => Math.min(loudness.length - 1, Math.floor(partOf(at) * loudness.length));
  /** While it plays this is asked twenty times a second, and the page is laid out again only for something new. */
  const state = (name, value) => {
    if (field.getAttribute(name) !== String(value)) field.setAttribute(name, value);
  };

  function paint() {
    const at = shown ?? heard;
    const written = clock(Math.floor(at));
    if (time.textContent !== written) time.textContent = written;
    paintButton(isPlaying);
    if (!reeds) return;
    reeds.choose(shown === null ? -1 : sliceOf(shown));
    reeds.play(partOf(heard));
    state("aria-valuenow", sliceOf(at));
    state("aria-valuetext", written);
  }

  /** Marks what is being said, and keeps it in sight for someone who reads along. */
  function follow() {
    const next = heard > 0 || isPlaying ? (lines.findLast((one) => one.start <= heard + 0.05) ?? null) : null;
    const list = lines[0]?.item.parentElement;
    list?.classList.toggle("is-heard", isPlaying);
    if (next === line) return;
    const box = list?.getBoundingClientRect();
    const isIn = (item) => {
      const place = item.getBoundingClientRect();
      return place.bottom > box.top && place.top < box.bottom;
    };
    const reads = !line || isIn(line.item);
    line?.item.classList.remove("is-now");
    next?.item.classList.add("is-now");
    line = next;
    if (next && isPlaying && reads) {
      const place = next.item.getBoundingClientRect();
      if (place.top < box.top || place.bottom > box.bottom) {
        list.scrollBy({ top: place.top - box.top - box.height / 3, behavior: calm.matches ? "auto" : "smooth" });
      }
    }
  }

  async function playFrom(at) {
    heard = seconds ? Math.min(Math.max(0, at), seconds) : 0;
    // Before it is asked: speakers that give up at once say so before the answer.
    isPlaying = true;
    try {
      await invoke("play_recording", { id, from: heard });
      failed(null);
    } catch (problem) {
      isPlaying = false;
      failed(problem);
    }
    paint();
    follow();
  }
  async function pause() {
    if (isPlaying) await invoke("pause_recording");
  }

  button.addEventListener("click", () => (isPlaying ? pause() : playFrom(heard)));

  for (const [name, value] of Object.entries({ role: "slider", tabindex: 0, "aria-label": say.say("page.field"), "aria-valuemin": 0 })) field.setAttribute(name, value);
  const across = (event) => {
    const box = field.getBoundingClientRect();
    const along = Math.min(1, Math.max(0, (event.clientX - box.left) / box.width));
    return mirrored ? 1 - along : along;
  };
  function leave() {
    hand = shown = null;
    paint();
  }
  field.addEventListener("pointermove", (event) => {
    const part = across(event);
    const x = part * field.clientWidth;
    if (hand) reeds?.brush(x, ((x - hand.x) * 1000) / Math.max(8, event.timeStamp - hand.time));
    hand = { x, time: event.timeStamp };
    shown = part * seconds;
    paint();
  });
  field.addEventListener("pointerleave", leave);
  field.addEventListener("blur", leave);
  field.addEventListener("click", (event) => playFrom(across(event) * seconds));
  field.addEventListener("keydown", (event) => {
    const by = { ArrowRight: mirrored ? -1 : 1, ArrowLeft: mirrored ? 1 : -1, ArrowUp: 1, ArrowDown: -1, PageUp: 10, PageDown: -10 }[event.key];
    const at = shown ?? heard;
    if (by) shown = Math.min(seconds, Math.max(0, at + (by * seconds) / loudness.length));
    else if (event.key === "Home") shown = 0;
    else if (event.key === "End") shown = seconds;
    else if (event.key === "Enter" || event.key === " ") playFrom(at);
    else return;
    event.preventDefault();
    event.stopPropagation();
    paint();
  });

  invoke("recording_loudness", { id }).then((slices) => {
    loudness = slices;
    field.hidden = !slices.some((one) => one > 0);
    field.setAttribute("aria-valuemax", slices.length - 1);
    grow();
  }, () => {});
  /**
   * The reeds grow once, when there is ground under them. After that they are
   * only drawn: WebKit on Linux loses the picture of a canvas that the list has
   * put in its place again.
   */
  function grow() {
    if (reeds) return paint();
    if (!loudness || field.hidden || !canvas.clientWidth) return;
    reeds = growDays(canvas, loudness);
    paint();
  }
  paint();

  return {
    id,
    node,
    grow,
    pause,
    /** The lines of what was said: `{ item, text, start, end }`. */
    reads(next) {
      lines = next;
      line = null;
      for (const { text, start, end } of lines) {
        text.addEventListener("click", (event) => {
          // Marking words to copy them is not a wish to hear them.
          if (!getSelection().isCollapsed) return;
          const letter = letterAt(text, event);
          if (letter !== null) playFrom(momentOfWord(text.textContent, letter, start, end));
        });
      }
      follow();
    },
    /** What the app says about the sound. */
    heard({ at, level, playing, ended }) {
      isPlaying = playing;
      heard = ended ? 0 : at;
      if (reeds && playing && !calm.matches && level > 0.02) reeds.brush(partOf(at) * field.clientWidth, level * 0.2 * field.clientWidth);
      paint();
      follow();
    },
    close() {
      pause();
      reeds?.clear();
    },
  };
}
