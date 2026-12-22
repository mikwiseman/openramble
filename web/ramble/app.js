// Ramble in a tab: hold Space or the red button, talk, and the words stand on
// the page. The engine and the model work in worker.js; this file is what a
// person sees and presses.

import { grow } from "./field.js";
import { words } from "./l10n.mjs";
import { listen, read } from "./microphone.js";

const el = (id) => document.getElementById(id);
const paper = el("paper");
const record = el("record");
const pick = el("shape");
const KEEP = "ramble-text";
/** A press shorter than this starts a dictation that goes on by itself. */
const TAP = 400;
const RECIPES = ["bullets", "actionItems", "spec", "email", "post"];

const say = words(await language());
document.documentElement.lang = say.language;
document.documentElement.dir = say.direction;
say.paint(document);
// The site has a page in each of these languages, and the English one at its root.
if (say.language !== "en") el("get-app").href += say.language;

async function language() {
  const { languages, right } = await (await fetch(new URL("./words/languages.json", import.meta.url))).json();
  const wanted = [new URLSearchParams(location.search).get("lang"), ...navigator.languages].filter(Boolean);
  // Hebrew has an old name too, and some browsers still give it.
  const found = wanted.map((tag) => tag.toLowerCase().split("-")[0].replace(/^iw$/, "he")).find((tag) => languages.includes(tag)) ?? "en";
  const strings = await (await fetch(new URL(`./words/${found}.json`, import.meta.url))).json();
  const locale = navigator.languages.find((tag) => tag.toLowerCase().startsWith(found)) ?? found;
  return { strings, language: found, locale, direction: right.includes(found) ? "rtl" : "ltr", languages };
}

// ---- the desk -------------------------------------------------------------------

const asked = new Map();
let desk = null;
let count = 0;

/** Asks worker.js for something and waits for the answer. */
function ask(job, details = {}, { move = [], piece } = {}) {
  return new Promise((done, failed) => {
    const id = (count += 1);
    asked.set(id, { done, failed, piece });
    desk.postMessage({ id, job, ...details }, move);
  });
}

function answered({ data }) {
  if (data.what === "received") return received(data);
  const waiting = asked.get(data.id);
  if (data.what === "piece") return waiting.piece?.(data.part);
  asked.delete(data.id);
  if (data.what === "done") waiting.done(data.answer);
  else waiting.failed(Object.assign(new Error(data.detail), { kind: data.kind }));
}

// ---- the model ------------------------------------------------------------------

/** opening, away, coming, ready, stopped; or old and phone, where it never comes. */
let stage = "opening";
let size = 0;
let come = 0;
let waiting = false;
let trouble = "";

const field = grow(el("field"), { size: "stage", seed: 7 });
const meadow = grow(el("meadow"), { size: "stage", seed: 7, hears: false });

function received(news) {
  come = news.received;
  waiting = news.waiting;
  paint();
}

async function bring() {
  stage = "coming";
  trouble = "";
  paint();
  // So that the browser does not drop the model when the disk gets full.
  navigator.storage.persist?.().catch(() => {});
  try {
    await ask("bring");
    stage = "ready";
  } catch (error) {
    stage = "stopped";
    trouble =
      error.kind === "full" ? say.say("web.full", { size: say.size(size) })
      : error.kind === "connection" ? say.say("voice.stalled")
      : error.kind === "damaged" ? say.say("voice.damaged", { reason: "SHA-256" })
      : say.say("download.failed", { detail: error.message });
    // The words that were already said wait on, and are asked for again.
  }
  paint();
}

// ---- dictations -----------------------------------------------------------------

/** idle, starting, live, or stopping. */
let phase = "idle";
let ear = null;
let began = 0;
let press = 0;
let wish = "";
/** Sound whose words are still to come. */
const takes = new Set();

async function begin() {
  if (phase !== "idle") return;
  phase = "starting";
  wish = "";
  paint();
  try {
    ear = await listen();
  } catch (error) {
    phase = "idle";
    paint();
    note(say.label(error.name === "NotAllowedError" ? "take.microphonePermission" : "take.noMicrophone"));
    return;
  }
  phase = "live";
  began = performance.now();
  ear.lost(finish);
  paint();
  meter();
  if (wish === "finish") finish();
}

/** Stops listening and has the words written. */
async function finish() {
  if (phase === "starting") wish = "finish";
  if (phase !== "live") return;
  phase = "stopping";
  paint();
  const heard = await ear.stop();
  ear = null;
  phase = "idle";
  // A touch of the button is not a dictation.
  if (heard.sound.length < heard.rate * 0.3) return paint();
  write({ ...heard, dictated: true });
}

/** Has the sound of `take` turned into words on the page. The sound stays until they are there. */
async function write(take) {
  takes.add(take);
  take.part = 0;
  paint();
  try {
    const { sound, rate, dictated } = take;
    const text = await ask("hear", { sound, rate, dictated }, { piece: (part) => { take.part = part; paint(); } });
    takes.delete(take);
    if (text) put(text);
    paint();
    if (!text) note(say.say("take.nothingToInsert"));
  } catch {
    takes.delete(take);
    keepForAnotherTry(take);
    paint();
  }
}

function keepForAnotherTry(take) {
  const row = document.createElement("li");
  const text = document.createElement("span");
  text.textContent = say.say("web.failed");
  const again = document.createElement("button");
  again.type = "button";
  again.className = "btn soft";
  again.textContent = say.label("voice.retry");
  again.onclick = () => {
    row.remove();
    write(take);
  };
  row.append(text, again);
  el("failed").append(row);
}

async function open(files) {
  for (const file of files) {
    try {
      write({ ...(await read(file)), dictated: false });
    } catch {
      note(say.say("web.unreadable"));
    }
  }
}

function meter() {
  if (phase !== "live") return;
  field.level(ear.level());
  tell();
  requestAnimationFrame(meter);
}

// ---- the sheet ------------------------------------------------------------------

/** The words before they were given a shape, while nobody has changed them since. */
let plain = null;
let cleared = "";

function keep() {
  try {
    if (paper.value) localStorage.setItem(KEEP, paper.value);
    else localStorage.removeItem(KEEP);
  } catch {
    // A private window keeps nothing. The words are on the page.
  }
}

function put(text) {
  const before = paper.value.trimEnd();
  paper.value = before ? `${before}\n\n${text}` : text;
  changed();
  scrollTo({ top: document.body.scrollHeight, behavior: "smooth" });
}

function changed() {
  plain = null;
  el("shape").value = "";
  cleared = "";
  keep();
  paint();
}

async function shape(recipe) {
  plain ??= paper.value;
  const from = plain;
  paper.value = recipe ? await ask("shape", { words: from, recipe: RECIPES.indexOf(recipe) }) : from;
  if (!recipe) plain = null;
  keep();
  paint();
}

/** Where the browser does not size a text field by its words. */
function fit() {
  if (CSS.supports("field-sizing", "content")) return;
  paper.style.height = "auto";
  paper.style.height = `${paper.scrollHeight}px`;
}

// ---- what is seen ---------------------------------------------------------------

let noted = "";
let noteEnds = 0;

/** Says one thing for a few seconds. */
function note(text) {
  noted = text;
  clearTimeout(noteEnds);
  noteEnds = setTimeout(() => { noted = ""; tell(); }, 6000);
  tell();
}

function clock() {
  const seconds = Math.floor((performance.now() - began) / 1000);
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
}

function tell() {
  const writing = [...takes][0];
  const line =
    phase === "live" ? `${say.label("take.listening")} · ${clock()}`
    : phase === "starting" ? say.label("take.starting")
    : noted ? noted
    : takes.size && stage !== "ready" ? say.label("meetings.waitingForModel")
    : takes.size ? `${say.label("take.writing")}${writing?.part ? ` · ${say.number(writing.part, { style: "percent" })}` : ""}`
    : stage === "ready" && paper.value && document.activeElement !== paper ? say.say("stage.headline", { key: say.label("web.space") })
    : "";
  if (el("status").textContent !== line) el("status").textContent = line;
}

function show(node, seen) {
  node.hidden = !seen;
}

function paint() {
  document.body.dataset.stage = stage;
  const written = Boolean(paper.value);
  show(el("sheet"), written);
  // The words of an earlier visit are here before the model is.
  show(el("hello"), stage !== "opening" && !(written && stage === "ready"));
  pick.options[0].textContent = say.label(plain === null ? "shape.title" : "shape.original");
  if (written) fit();

  const headline = el("headline");
  if (stage === "ready") {
    const key = Object.assign(document.createElement("kbd"), { className: "key", textContent: say.label("web.space") });
    say.into(headline, "stage.headline", { key });
  } else {
    headline.textContent = say.say(stage === "old" ? "web.old" : stage === "phone" ? "web.phone" : "welcome.gesture");
  }
  el("lead").textContent = stage === "old" || stage === "phone" ? "" : say.say("web.private");
  show(el("download"), stage === "away");
  show(el("again"), stage === "stopped");
  show(el("app-store"), stage === "phone" && !/Android/.test(navigator.userAgent));
  show(el("google-play"), stage === "phone" && /Android/.test(navigator.userAgent));
  show(el("choose"), stage === "ready" && !cleared);
  show(el("undo"), !written && Boolean(cleared));
  el("small").textContent =
    stage === "away" ? say.say("wizard.downloadNote", { size: say.size(size) })
    : stage === "coming" && come >= size ? say.label("try.almostReady")
    : stage === "coming" ? say.say(waiting ? "voice.stalledProgress" : "web.coming", { progress: say.progress(come, size) })
    : stage === "stopped" ? trouble
    : "";

  const writing = takes.size > 0 && stage === "ready";
  document.body.classList.toggle("busy", phase !== "idle" || writing);
  document.body.classList.toggle("written", written);
  record.dataset.phase = phase === "live" || phase === "starting" ? "live" : "idle";
  show(record, stage === "ready" || stage === "coming");
  record.setAttribute("aria-label", say.label(phase === "live" ? "meetings.stop" : "nav.dictate"));
  field.phase(phase === "live" ? "listening" : writing ? "writing" : "resting");
  // A picture that nobody sees does not move.
  if (written) meadow.clear();
  else meadow.phase(phase === "idle" && !writing ? "listening" : "paused");
  tell();
}

// ---- hands ----------------------------------------------------------------------

function down() {
  if (record.hidden) return;
  if (phase === "live") {
    press = 0;
    finish();
  } else {
    press = performance.now();
    begin();
  }
}
function up() {
  if (!press) return;
  const held = performance.now() - press;
  press = 0;
  if (held >= TAP) finish();
}

record.addEventListener("pointerdown", (event) => {
  if (!event.isPrimary || event.button !== 0) return;
  record.setPointerCapture(event.pointerId);
  down();
});
for (const event of ["pointerup", "pointercancel"]) record.addEventListener(event, up);
// A screen reader presses without a pointer.
record.addEventListener("click", (event) => {
  if (event.detail === 0 && event.pointerType !== "mouse") {
    down();
    press = 0;
  }
});

// A hand strokes the reeds of the empty page.
let hand = null;
addEventListener("pointermove", (event) => {
  const x = say.direction === "rtl" ? innerWidth - event.clientX : event.clientX;
  if (hand) meadow.brush(x, ((x - hand.x) * 1000) / Math.max(8, event.timeStamp - hand.time));
  hand = { x, time: event.timeStamp };
});

const types = (node) => node.closest?.("textarea, input, select, a, button:not(#record)");
addEventListener("keydown", (event) => {
  if (event.key === "Escape") paper.blur();
  if (event.code !== "Space" || event.ctrlKey || event.altKey || event.metaKey || types(event.target)) return;
  event.preventDefault();
  if (!event.repeat) down();
});
addEventListener("keyup", (event) => {
  if (event.code !== "Space" || types(event.target)) return;
  event.preventDefault();
  up();
});
// The key is let go in another window: nobody would hear of it.
addEventListener("blur", up);

el("download").onclick = bring;
el("again").onclick = bring;
el("choose").onclick = () => el("file").click();
el("file").onchange = ({ target }) => {
  open([...target.files]);
  target.value = "";
};
addEventListener("dragover", (event) => {
  event.preventDefault();
  document.body.classList.toggle("over", stage === "ready" || stage === "coming");
});
addEventListener("dragleave", (event) => { if (!event.relatedTarget) document.body.classList.remove("over"); });
addEventListener("drop", (event) => {
  event.preventDefault();
  document.body.classList.remove("over");
  if (stage === "ready" || stage === "coming") open([...event.dataTransfer.files]);
});

paper.addEventListener("input", changed);
for (const event of ["focus", "blur"]) paper.addEventListener(event, tell);
// Space belongs to the voice again after a click. A person who came to the
// button with the keyboard stays on it.
addEventListener("click", (event) => { if (event.detail && event.target.closest("button, a")) document.activeElement?.blur(); });
el("copy").onclick = async () => {
  try {
    await navigator.clipboard.writeText(paper.value);
  } catch {
    paper.select();
    return;
  }
  el("copy").textContent = say.label("history.copied");
  setTimeout(() => { el("copy").textContent = say.label("history.copy"); }, 1600);
};
el("clear").onclick = () => {
  const words = plain ?? paper.value;
  paper.value = "";
  changed();
  cleared = words;
  paint();
};
el("undo").onclick = () => {
  paper.value = cleared;
  changed();
};
pick.append(new Option(say.label("shape.title"), "", true), ...RECIPES.map((recipe) => new Option(say.label(`shape.${recipe}`), recipe)));
let clicked = false;
pick.onpointerdown = () => { clicked = true; };
pick.onkeydown = () => { clicked = false; };
pick.onchange = () => {
  shape(pick.value);
  if (clicked) pick.blur();
};

addEventListener("beforeunload", (event) => { if (phase === "live" || takes.size || el("failed").children.length) event.preventDefault(); });

// ---- the beginning ---------------------------------------------------------------

const phone = navigator.userAgentData?.mobile ?? (/iPhone|iPad|Android/.test(navigator.userAgent) || (/Mac/.test(navigator.platform) && navigator.maxTouchPoints > 1));
const SIMD = [0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 10, 1, 8, 0, 65, 0, 253, 15, 253, 98, 11];

try {
  paper.value = localStorage.getItem(KEEP) ?? "";
} catch {
  // A private window has nothing to bring back.
}
if (phone) {
  stage = "phone";
} else if (!crossOriginIsolated || !globalThis.SharedArrayBuffer || !navigator.storage?.getDirectory || !WebAssembly.validate(new Uint8Array(SIMD))) {
  stage = "old";
} else {
  desk = new Worker(new URL("./worker.js", import.meta.url), { type: "module" });
  desk.onmessage = answered;
  try {
    const here = await ask("begin");
    ({ size, begun: come } = here);
    stage = here.ready ? "ready" : "away";
    // A download that was cut short goes on by itself: it was asked for.
    if (!here.ready && come) bring();
  } catch (error) {
    stage = "stopped";
    trouble = say.say("download.failed", { detail: error.message });
  }
}
paint();
