// The picture of a year on the page of numbers (poster.js draws it): a small one
// beside them, and the large one that a press opens.

import { onColours, paintOf, sharpen, still } from "./field.js";
import { dayBefore } from "./l10n.mjs";
import { drawYear, PAGE, plantYear } from "./poster.js";

const WRITES = 1600; // milliseconds

/**
 * Puts the picture of `numbers` on `dialog`. `say` is the language of the page,
 * and `save` is given the picture as a PNG. Gives back what takes it all away.
 */
export function showPicture(dialog, { year, today }, say, save) {
  const part = (name) => dialog.querySelector(`[data-part="${name}"]`);
  const [small, large, button, news] = ["year", "picture", "save", "news"].map(part);
  small.hidden = year.length === 0;
  if (small.hidden) return () => {};

  const page = plantYear({ days: year });
  const total = year.reduce((sum, { words }) => sum + words, 0);
  const caption = {
    words: say.count("stats.words", total),
    span: say.months(dayBefore(year[0].day, 0), dayBefore(today, 0)),
    isMirrored: say.direction === "rtl",
  };
  let began = null; // when the large one began to write itself
  let frame = 0;

  function draw(canvas, context, grown) {
    const { ink, page: paper, sunHigh } = paintOf(small, "--ink");
    drawYear(context, page, { page: paper, ink, sun: sunHigh, face: getComputedStyle(dialog).fontFamily }, { ...caption, grown });
  }
  function paint(canvas, grown = 1) {
    const context = canvas.getContext("2d");
    sharpen(canvas, context);
    context.scale(canvas.clientWidth / PAGE.width, canvas.clientWidth / PAGE.width);
    draw(canvas, context, grown);
  }
  function turn(now) {
    cancelAnimationFrame(frame);
    began ??= now;
    const grown = still.matches ? 1 : Math.min(1, (now - began) / WRITES);
    paint(large.querySelector("canvas"), grown);
    frame = grown < 1 ? requestAnimationFrame(turn) : 0;
  }
  function look() {
    if (!large.hidden) turn(performance.now());
    else paint(small.querySelector("canvas"));
  }

  /** The large picture in the place of the numbers, or the numbers again. */
  function open(isOpen) {
    part("numbers").hidden = isOpen;
    large.hidden = !isOpen;
    news.hidden = true;
    dialog.setAttribute("aria-labelledby", isOpen ? "picture-title" : "numbers-title");
    began = null;
    look();
    (isOpen ? button : small).focus();
  }
  async function keep() {
    // A disabled button would lose the keyboard.
    if (button.ariaDisabled === "true") return;
    button.ariaDisabled = "true";
    const canvas = document.createElement("canvas");
    Object.assign(canvas, { width: PAGE.width * 2, height: PAGE.height * 2 });
    const context = canvas.getContext("2d");
    context.scale(2, 2);
    draw(canvas, context, 1);
    const png = await new Promise((done) => canvas.toBlob(done, "image/png"));
    const problem = await save(await png.arrayBuffer());
    button.ariaDisabled = "false";
    news.querySelector("i").className = `sg ${problem ? "need" : "done"}`;
    news.querySelector("span").textContent = problem ?? say.say("stats.saved");
    news.hidden = false;
  }

  const back = part("back");
  const onOpen = () => open(true);
  const onBack = () => open(false);
  // Escape goes back to the numbers first.
  function onCancel(event) {
    if (large.hidden) return;
    event.preventDefault();
    open(false);
  }
  const listeners = [[small, "click", onOpen], [back, "click", onBack], [button, "click", keep], [dialog, "cancel", onCancel]];
  for (const [on, name, listener] of listeners) on.addEventListener(name, listener);
  const resized = new ResizeObserver(look);
  resized.observe(dialog);
  const settled = onColours(look);
  large.querySelector("canvas").setAttribute("aria-label", `${caption.words}, ${caption.span}`);
  look();

  return () => {
    for (const [on, name, listener] of listeners) on.removeEventListener(name, listener);
    resized.disconnect();
    settled();
    cancelAnimationFrame(frame);
    part("numbers").hidden = false;
    large.hidden = true;
    dialog.setAttribute("aria-labelledby", "numbers-title");
  };
}
