// The foot of Home: how much was said, and a field with one reed for every day.
// Moving through the field with the pointer or the keys reads the days out, and
// a click opens what was said on one. The numbers open the picture of the year.
// The field grows once and then stands still until a hand moves it: nothing
// runs while nothing moves.

import { onColours, paintOf, sharpen, still } from "../field.js";
import { dayBefore } from "../l10n.mjs";
import { drawYear, PAGE, plantYear } from "../poster.js";
import { blade, clamp, rgba } from "../reeds.js";
import { app } from "./app.js";
import { attribute, make, part, show, write } from "./dom.js";
import { BARE, facts, isUp, lastWinds, plantField, saidOn } from "./home-rules.mjs";
import { isPlainKey } from "./keys.mjs";

/** How long the field needs to grow, and one reed that became longer. Milliseconds. */
const GROWS = 1000;
const RISES = 600;
/** How long the other days need to step back from the one that is read out. */
const DIMS = 0.14; // seconds
const TICK = 1 / 120;
/** So little is not seen moving. */
const REST = 0.002;

/** The reeds on `canvas`, which reach beyond the padding of its host. It draws nothing before `start`. */
function reedsOn(canvas) {
  const context = canvas.getContext("2d");
  let words = [];
  let bends = [];
  let side = 0; // from the edge of the canvas to the first reed
  let reeds = [];
  let size = { width: 0, height: 0 };
  let colours = null;
  let isStarted = false;
  let began = 0; // when it began to grow
  let grows = GROWS;
  let chosen = null;
  let last = null; // the day that was read out before: it stays dark while the others come back
  let dim = 0; // 0 all of them, 1 only the chosen one
  let before = 0;
  let left = 0;
  let frame = 0;

  function lay() {
    const { clientWidth: width, clientHeight: height } = canvas;
    if (!width || !height) return false;
    const old = reeds;
    side = parseFloat(getComputedStyle(canvas.parentElement).paddingInlineStart);
    reeds = plantField({ words, bends, width, height, side });
    // The last one is today in both.
    reeds.forEach((reed, at) => {
      const was = old[at + old.length - reeds.length];
      Object.assign(reed, { push: was?.push ?? 0, speed: was?.speed ?? 0, from: was ? was.long : 0, long: was?.long ?? 0 });
    });
    size = { width, height };
    sharpen(canvas, context);
    return true;
  }
  function move() {
    if (isStarted) frame ||= requestAnimationFrame(turn);
  }
  function turn(now) {
    frame = 0;
    if ((!size.width || canvas.clientWidth !== size.width || canvas.clientHeight !== size.height) && !lay()) return;
    colours ??= paintOf(canvas, "--ink");
    began ||= now;
    const grown = still.matches ? 1 : Math.min(1, (now - began) / grows);
    const passed = before ? Math.min(0.1, (now - before) / 1000) : 0;
    const goal = chosen === null ? 0 : 1;
    dim = still.matches ? goal : goal ? Math.min(1, dim + passed / DIMS) : Math.max(0, dim - passed / DIMS);
    let isQuiet = grown === 1 && dim === goal;
    for (left += passed; left >= TICK; left -= TICK) {
      for (const reed of reeds) {
        reed.speed -= (reed.push * reed.stiff + reed.speed * 7.2) * TICK;
        reed.push += reed.speed * TICK;
      }
    }
    reeds.forEach((reed, at) => {
      if (Math.abs(reed.push) < REST && Math.abs(reed.speed) < REST * 5) reed.push = reed.speed = 0;
      else isQuiet = false;
      // The whole field grows from the first day on, a day of a grown one by itself.
      reed.long = reed.from + (reed.tall - reed.from) * isUp(grown, grows === GROWS ? at / reeds.length : 0);
    });
    paint();
    before = isQuiet ? 0 : now;
    if (!isQuiet) move();
    else if (chosen === null) last = null;
  }
  function paint() {
    context.clearRect(0, 0, size.width, size.height);
    const read = chosen ?? last;
    reeds.forEach((reed, at) => {
      if (reed.long < 0.5) return;
      const lean = reed.rest + reed.push;
      const low = lean * 0.3;
      const { x, long } = reed;
      const path = new Path2D();
      blade(path, [x, size.height], [x + Math.sin(low) * long * 0.52, size.height - Math.cos(low) * long * 0.52], [x + Math.sin(lean) * long, size.height - Math.cos(lean) * long], reed.width, 0.35);
      const ink = at === read ? 1 : Math.min(reed.ink, 0.3);
      context.fillStyle = rgba(colours.ink, reed.ink + (ink - reed.ink) * dim);
      context.fill(path);
    });
  }

  const resized = new ResizeObserver(move);
  const settled = onColours(() => {
    colours = null;
    move();
  });
  return {
    /** Other days: what they have in common stays where it is, and what is new grows. */
    set(nextWords, nextBends = []) {
      const isSame = words.length === nextWords.length && words.every((one, at) => one === nextWords[at]) && bends.every((one, at) => one === nextBends[at]);
      if (isSame) return;
      [words, bends] = [nextWords, nextBends];
      if (reeds.length) {
        grows = RISES;
        began = 0;
      }
      size = { width: 0, height: 0 };
      move();
    },
    start() {
      if (isStarted) return;
      isStarted = true;
      resized.observe(canvas);
      move();
    },
    /** The day that is read out, or null. */
    choose(day) {
      if (day === null) last = chosen;
      chosen = day;
      move();
    },
    /** The day whose reed stands closest to `x`. */
    dayAt: (x) => clamp(Math.floor(((x - side) / Math.max(1, canvas.clientWidth - side * 2)) * words.length), 0, words.length - 1),
    /** A hand at `x`, moving by `speed` points a second: the reeds there give way. */
    brush(x, speed) {
      if (still.matches) return;
      const push = clamp(speed / size.width, -3, 3) * 2.2;
      for (const reed of reeds) {
        const near = (reed.x - x) / (size.width * 0.035);
        reed.speed = clamp(reed.speed + push * Math.exp(-near * near), -9, 9);
      }
      move();
    },
    close() {
      resized.disconnect();
      settled();
      cancelAnimationFrame(frame);
      isStarted = false;
    },
  };
}

/** The picture of the year, small. It is drawn for other numbers and for other colours. */
function yearOn(canvas) {
  let year = null;
  const draw = () => {
    if (!year?.length || !canvas.clientWidth) return;
    const context = canvas.getContext("2d");
    sharpen(canvas, context);
    context.scale(canvas.clientWidth / PAGE.width, canvas.clientWidth / PAGE.width);
    const { ink, page, sunHigh } = paintOf(canvas, "--ink");
    drawYear(context, plantYear({ days: year }), { page, ink, sun: sunHigh, face: "sans-serif" }, { words: "", span: "", isMirrored: app.say.direction === "rtl" });
  };
  const settled = onColours(draw);
  return {
    set(next) {
      if (next === year) return;
      year = next;
      draw();
    },
    close: settled,
  };
}

/** `isSeen()` is whether anybody can see the window. The field waits for that. `toYear(does)` opens the picture of the year from the control `does`. */
export function numbersFoot(frame, isSeen, toYear) {
  const { say } = app;
  const node = make("div", { className: "home-foot" });
  const drawn = part(node);
  let numbers = null;
  let foot = null; // what is drawn: see below
  let day = null; // the one that is read out
  let hand = null;

  const isRight = say.direction === "rtl";
  const lastDay = () => numbers.days.length - 1;
  const dateOf = (at) => dayBefore(numbers.today, lastDay() - at);
  const opened = (at) => saidOn(dateOf(at), [...app.history, ...app.recordings]);

  /** Reads out one day or, with null, everything. */
  function read(next) {
    day = next;
    write(foot.count, say.count("stats.words", day === null ? numbers.words : numbers.days[day]));
    write(foot.about, day === null ? facts(say, numbers) : say.day(dateOf(day), "long"));
    foot.reeds.choose(day);
    foot.field.classList.toggle("leads", day !== null && opened(day) !== null);
    const spoken = day ?? lastDay();
    attribute(foot.field, "aria-valuemax", lastDay());
    attribute(foot.field, "aria-valuenow", spoken);
    attribute(foot.field, "aria-valuetext", `${say.day(dateOf(spoken), "long")}, ${say.count("stats.words", numbers.days[spoken])}`);
  }
  function onMove(event) {
    const box = foot.field.getBoundingClientRect();
    const x = isRight ? box.right - event.clientX : event.clientX - box.left;
    if (hand) foot.reeds.brush(x, ((x - hand.x) * 1000) / Math.max(8, event.timeStamp - hand.at));
    hand = { x, at: event.timeStamp };
    const under = foot.reeds.dayAt(x);
    if (under !== day) read(under);
  }
  function onLeave() {
    hand = null;
    if (!foot.field.matches(":focus-visible")) read(null);
  }
  function open() {
    const id = opened(day ?? lastDay());
    if (id) frame.openSaid(id);
  }
  function onKey(event) {
    if (!isPlainKey(event)) return;
    const [forward, back] = isRight ? ["ArrowLeft", "ArrowRight"] : ["ArrowRight", "ArrowLeft"];
    const from = day ?? lastDay();
    const to = { [forward]: day === null ? from : from + 1, [back]: from - 1, PageUp: from + 7, PageDown: from - 7, Home: 0, End: lastDay() }[event.key];
    if (event.key === "Enter" || event.key === " ") open();
    else if (to !== undefined) read(clamp(to, 0, lastDay()));
    else return;
    event.preventDefault();
  }

  /** The days, and the numbers over them. */
  function withDays() {
    const canvas = make("canvas", { "aria-hidden": "true" });
    const field = make("div", { className: "home-days", role: "slider", tabIndex: 0, "aria-label": say.label("stats.title"), "aria-valuemin": 0, dataset: { does: "days" } }, canvas);
    for (const [name, then] of Object.entries({ pointerdown: onMove, pointermove: onMove, pointerleave: onLeave, click: open, keydown: onKey, blur: () => read(null) })) field.addEventListener(name, then);
    const count = make("span", { className: "home-count" });
    const about = make("span", { className: "home-about" });
    const small = make("canvas", { "aria-hidden": "true" });
    const name = say.label("stats.picture");
    const year = make("button", { type: "button", className: "home-year", title: name, "aria-label": name, dataset: { does: "year" } }, small);
    year.addEventListener("click", () => toYear("year"));
    const words = make("button", { type: "button", className: "home-numbers", title: name, dataset: { does: "numbers" } }, count, about);
    words.addEventListener("click", () => toYear("numbers"));
    foot = { reeds: reedsOn(canvas), field, count, about, year: yearOn(small), hasYear: year };
    return [make("div", { className: "home-over" }, words, year), make("div", { className: "home-room" }, field)];
  }
  /** Before the first dictation there are no zeros, only a sentence and bare ground. */
  function withoutDays() {
    const canvas = make("canvas", {});
    foot = { reeds: reedsOn(canvas) };
    foot.reeds.set(BARE);
    return [make("div", { className: "home-room" }, make("p", { className: "home-first" }, say.say("home.firstReed")), make("div", { className: "home-days", "aria-hidden": "true" }, canvas))];
  }

  function paint() {
    numbers = app.numbers;
    show(node, Boolean(numbers));
    if (!numbers) return;
    const hasDays = numbers.words > 0;
    drawn.draw([hasDays], () => {
      foot?.reeds.close();
      foot?.year?.close();
      return hasDays ? withDays() : withoutDays();
    });
    if (hasDays) {
      foot.reeds.set(numbers.days, lastWinds(numbers.year, numbers.days.length));
      if (day !== null && day > lastDay()) day = null;
      read(day);
      show(foot.hasYear, numbers.year.length > 0);
    }
    if (isSeen()) begin();
  }
  /** It is on the page and somebody can see it. */
  function begin() {
    if (!foot || !node.isConnected) return;
    foot.reeds.start();
    foot.year?.set(numbers.year);
  }
  return {
    node,
    paint,
    begin,
    close() {
      foot?.reeds.close();
      foot?.year?.close();
    },
  };
}
