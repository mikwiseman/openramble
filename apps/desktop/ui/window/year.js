// The picture of a year as large as the sheet lets it be, and beside it what the
// numbers say in words. The picture writes itself once and then stands still. It
// can be kept as a file.

import { onColours, paintOf, sharpen, still } from "../field.js";
import { dayBefore } from "../l10n.mjs";
import { drawYear, PAGE, plantYear } from "../poster.js";
import { app, attempt } from "./app.js";
import { note, pageTitle, pill } from "./controls.js";
import { attribute, make, part, show, write } from "./dom.js";
import { paperSize } from "./home-rules.mjs";
import { lengthSaid } from "./said-rules.mjs";

const WRITES = 1600; // milliseconds
/** The file has two pixels for each point of the picture. */
const SHARP = 2;
/** Words a minute that people type on average (`TYPING_WORDS_PER_MINUTE` in ramble-history). */
const TYPING = 53;

export function yearPage(frame) {
  const { say } = app;
  let year = null; // the days, as planted reeds
  let days = null;
  let caption = {};
  let began = null; // when it began to write itself
  let turns = 0;

  const save = pill({ label: say.label("stats.save"), kind: "ink", does: "save", act: keep });
  const done = pill({ label: say.label("sign.done"), kind: "quiet", does: "done", act: () => frame.leave() });
  const canvas = make("canvas", { className: "year-paper", role: "img" });
  const facts = make("dl", { className: "year-facts" });
  const about = make("p", { className: "year-note" });
  const news = make("div", { className: "year-news", role: "status" });
  const beside = make("div", { className: "year-beside" }, news, facts, about);
  const stage = make("div", { className: "year-show" }, canvas, beside);
  const node = make("div", { className: "page year" }, make("div", { className: "year-head" }, pageTitle(say.label("stats.picture")), make("div", { className: "year-acts" }, save, done)), stage);
  const drawn = part(facts);

  // ---------- the picture ----------
  function drawOn(context, grown) {
    const { ink, page, sunHigh } = paintOf(canvas, "--ink");
    drawYear(context, year, { page, ink, sun: sunHigh, face: getComputedStyle(node).fontFamily }, { ...caption, grown });
  }
  function turn(now) {
    turns = 0;
    if (!canvas.clientWidth) return;
    began ??= now;
    const grown = still.matches ? 1 : Math.min(1, (now - began) / WRITES);
    const context = canvas.getContext("2d");
    sharpen(canvas, context);
    context.scale(canvas.clientWidth / PAGE.width, canvas.clientWidth / PAGE.width);
    drawOn(context, grown);
    if (grown < 1) look();
  }
  function look() {
    if (year) turns ||= requestAnimationFrame(turn);
  }
  /** The picture is as high as the room for it, and leaves some for the words beside it. */
  function lay() {
    const { width, height } = paperSize(stage.clientWidth, stage.clientHeight);
    canvas.style.width = `${width}px`;
    canvas.style.height = `${height}px`;
    look();
  }
  const resized = new ResizeObserver(lay);
  resized.observe(stage);
  const settled = onColours(look);

  // ---------- keeping it ----------
  let isSaving = false;
  async function keep() {
    if (isSaving || !year) return;
    isSaving = true;
    news.replaceChildren();
    const whole = make("canvas", { width: PAGE.width * SHARP, height: PAGE.height * SHARP });
    const context = whole.getContext("2d");
    context.scale(SHARP, SHARP);
    drawOn(context, 1);
    const png = await new Promise((then) => whole.toBlob(then, "image/png"));
    // Without a picture the app says that there is none.
    const worked = await attempt("save_picture", png ? await png.arrayBuffer() : new ArrayBuffer(0));
    isSaving = false;
    if (worked) news.replaceChildren(note(say.say("stats.saved"), { icon: "done" }));
  }

  // ---------- the numbers ----------
  function paint() {
    const { numbers } = app;
    const hasYear = Boolean(numbers?.year.length);
    show(save, hasYear);
    show(canvas, hasYear);
    show(beside, Boolean(numbers));
    if (!numbers) return;
    if (hasYear && days !== numbers.year) {
      days = numbers.year;
      year = plantYear({ days });
      caption = {
        words: say.count("stats.words", days.reduce((sum, { words }) => sum + words, 0)),
        span: say.months(dayBefore(days[0].day, 0), dayBefore(numbers.today, 0)),
        isMirrored: say.direction === "rtl",
      };
      attribute(canvas, "aria-label", `${caption.words}, ${caption.span}`);
      look();
    }
    const values = [
      ["stats.reclaimed", numbers.minutesSaved < 1 ? say.minutes(numbers.minutesSaved) : lengthSaid(say, numbers.minutesSaved * 60)],
      ["stats.wpm", say.number(Math.round(numbers.wordsPerMinute))],
      ["stats.streak", say.number(numbers.daysInARow)],
    ];
    drawn.draw([JSON.stringify(values)], () => values.map(([id, value]) => make("div", {}, make("dt", {}, say.label(id)), make("dd", {}, value))));
    write(about, `${say.say("stats.typing", { n: say.number(TYPING) })} ${say.say("stats.note")}`);
  }
  paint();

  return {
    node,
    paint(changed) {
      if (changed.has("numbers")) paint();
    },
    land: () => (save.hidden ? done : save).focus(),
    close() {
      resized.disconnect();
      settled();
      cancelAnimationFrame(turns);
      year = null;
    },
  };
}
