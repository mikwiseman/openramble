// A recording as it was said: who, when, and their words. A click on a time or
// on a word plays from there. The stretch that is heard is marked and stays in
// sight, until the person scrolls to read somewhere else.
//
// Hours of talk stand here. They are laid out in parts, and the browser lays
// out only the parts near the window: the others hold as much room as they will
// need, as far as that can be reckoned.

import { momentOfWord } from "../moments.mjs";
import { app } from "./app.js";
import { clock } from "./controls.js";
import { attribute, make, own, reduced } from "./dom.js";
import { isPlainKey } from "./keys.mjs";
import { columnFor, linesIn, roomFor, together, turnAt } from "./recording-rules.mjs";
import { sound } from "./sound.js";

/** A line of the words and the letters it holds on a page of full width, until a part was laid out. */
const LINE = 27;
const LETTERS = 80;
/** The voice went somewhere else, and not only on. */
const JUMP = 1.5; // seconds
/** Where a stretch comes to stand when it is brought into sight, as a share of the height. */
const PLACE = 0.35;
const SCROLLS = new Set(["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End"]);

/** Where in `text` a click fell, counted in letters, or null beside it. */
function letterAt(text, { clientX, clientY }) {
  const place = document.caretPositionFromPoint?.(clientX, clientY);
  const range = place ? null : document.caretRangeFromPoint?.(clientX, clientY);
  const [node, offset] = place ? [place.offsetNode, place.offset] : [range?.startContainer, range?.startOffset];
  return text.firstChild && node === text.firstChild ? offset : null;
}

/**
 * The words of the recording `row`. `scroller` is what they scroll in, and
 * `canHear` whether its sound is there. After `node` is on the page, `begin()`
 * says so, and `close()` that it leaves it.
 */
export function theTalk(row, turns, scroller, { canHear }) {
  const names = { you: app.say.say("meetings.you"), them: app.say.say("meetings.them") };
  const column = columnFor(turns.filter(({ name }) => name).map(({ name }) => names[name]));
  const items = [];
  let pattern = null;
  const parts = together(turns).map((some) => make("div", { className: "talk-part" }, some.map(turnItem)));
  const node = make("div", { className: `talk${canHear ? " is-heard" : ""}${column ? "" : " is-one-voice"}`, role: "group", "aria-label": app.say.say("said.asSaid") }, parts);
  node.style.setProperty("--names", `${column}rem`);
  node.style.setProperty("--time", `${roomFor(clock(turns.at(-1).start))}rem`);

  /** Hours are many turns: each is a copy of the first one, with what is its own. */
  function turnItem({ start, text, isFailed, name, isFirst }) {
    const at = items.length;
    pattern ??= make("div", { className: "turn" },
      make("button", { type: "button", className: "turn-time", disabled: !canHear, tabIndex: -1 }), column > 0 && make("span", { className: "turn-name" }), own("", "p", "turn-words"));
    const item = pattern.cloneNode(true);
    const time = item.firstChild;
    const words = item.lastChild;
    const from = clock(start);
    time.textContent = from;
    time.title = app.say.say("recording.playFrom", { time: from });
    time.setAttribute("aria-label", time.title);
    time.dataset.does = `turn-${at}`;
    if (!at) time.tabIndex = 0;
    item.dataset.at = at;
    if (isFirst) item.classList.add("is-first");
    if (name) time.nextSibling.textContent = names[name];
    words.textContent = isFailed ? app.say.say("recording.partFailed") : text;
    if (isFailed) words.classList.add("is-quiet");
    items.push(item);
    return item;
  }

  // ---------- a click, and the keys ----------
  node.addEventListener("click", (event) => {
    if (!canHear) return;
    const time = event.target.closest(".turn-time");
    if (time) return sound.play(row, turns[time.parentElement.dataset.at].start);
    const words = event.target.closest(".turn-words:not(.is-quiet)");
    // Marking words to copy them is not a wish to hear them.
    if (!words || !getSelection().isCollapsed) return;
    const { start, end, text } = turns[words.parentElement.dataset.at];
    const letter = letterAt(words, event);
    if (letter !== null) sound.play(row, momentOfWord(text, letter, start, end));
  });
  // The times are one stop for the keyboard, and the arrows go from one to the next.
  let stop = 0;
  const timeOf = (at) => items[at].firstChild;
  const stopAt = (at) => {
    if (at === stop) return;
    timeOf(stop).tabIndex = -1;
    timeOf((stop = at)).tabIndex = 0;
  };
  node.addEventListener("keydown", (event) => {
    if (!event.target.matches(".turn-time") || !isPlainKey(event)) return;
    const to = { ArrowDown: stop + 1, ArrowUp: stop - 1, Home: 0, End: turns.length - 1 }[event.key];
    if (to === undefined) return;
    event.preventDefault();
    event.stopPropagation();
    stopAt(Math.min(turns.length - 1, Math.max(0, to)));
    timeOf(stop).focus({ preventScroll: true });
    show(stop, { isMoving: false, isOnlyIfOut: true });
  });
  node.addEventListener("focusin", (event) => event.target.matches(".turn-time") && stopAt(Number(event.target.parentElement.dataset.at)));

  // ---------- the voice ----------
  let now = -1;
  let position = 0;
  let wasPlaying = false;
  let isFollowing = true;
  let settles = 0;

  /** Twenty times a second while it plays: it changes the page only where another one begins to speak. */
  function follow() {
    const heard = sound.heard(row.id);
    const isPlaying = heard !== null && sound.isPlaying;
    const isElsewhere = Math.abs((heard ?? 0) - position) > JUMP || (isPlaying && !wasPlaying);
    if (isElsewhere) isFollowing = true;
    position = heard ?? 0;
    wasPlaying = isPlaying;
    const next = heard === null ? -1 : turnAt(turns, heard);
    if (next === now && !isElsewhere) return;
    mark(next);
    if (next >= 0 && isFollowing && node.isConnected) show(next, { isMoving: true, isOnlyIfOut: true });
  }
  function mark(next) {
    if (next === now) return;
    for (const [at, isNow] of [[now, false], [next, true]]) {
      if (at < 0) continue;
      items[at].classList.toggle("is-now", isNow);
      attribute(items[at], "aria-current", isNow ? "true" : null);
    }
    now = next;
    if (now >= 0 && !node.contains(document.activeElement)) stopAt(now);
  }

  /** Scrolls to a stretch. With `isOnlyIfOut` one that can be read where it is stays there. */
  function show(at, { isMoving, isOnlyIfOut = false }) {
    cancelAnimationFrame(settles);
    const box = scroller.getBoundingClientRect();
    const place = items[at].getBoundingClientRect();
    if (isOnlyIfOut && place.top >= box.top + 28 && (place.bottom <= box.bottom - 28 || place.top <= box.top + box.height * PLACE)) return;
    const by = place.top - box.top - box.height * PLACE;
    const isNear = Math.abs(by) < box.height * 1.5;
    scroller.scrollBy({ top: by, behavior: isMoving && isNear && !reduced.matches ? "smooth" : "instant" });
    // What was far away was not laid out yet, and stands a little elsewhere now.
    if (!isNear) settles = requestAnimationFrame(() => show(at, { isMoving: false }));
  }

  // Whoever scrolls wants to read something else. The page itself scrolls too,
  // so it is the hand and the keys that are listened to.
  const letGo = () => {
    isFollowing = false;
    cancelAnimationFrame(settles);
  };
  const byKey = (event) => SCROLLS.has(event.key) && letGo();
  const byBar = (event) => event.target === scroller && letGo();
  scroller.addEventListener("wheel", letGo, { passive: true });
  scroller.addEventListener("touchmove", letGo, { passive: true });
  scroller.addEventListener("keydown", byKey);
  scroller.addEventListener("pointerdown", byBar);

  let quiet = () => {};
  return {
    node,
    /** It is on the page: the first part is as high as it is, and the others are reckoned from it. */
    begin() {
      if (parts.length > 1) {
        const groups = together(turns);
        const line = parts[0].offsetHeight / linesIn(groups[0], LETTERS) || LINE;
        parts.forEach((one, at) => at && (one.style.containIntrinsicSize = `auto ${Math.round(line * linesIn(groups[at], LETTERS))}px`));
      }
      quiet = sound.on(follow);
      follow();
    },
    /** It is seen again, after something else stood in its place. */
    again() {
      if (now >= 0) show(now, { isMoving: false });
    },
    close() {
      quiet();
      cancelAnimationFrame(settles);
      for (const [name, then] of [["wheel", letGo], ["touchmove", letGo], ["keydown", byKey], ["pointerdown", byBar]]) scroller.removeEventListener(name, then);
    },
  };
}
