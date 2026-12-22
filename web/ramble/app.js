// Ramble in a tab: hold Space or the red button, talk, and the words stand on
// the page. The engine and the model work in worker.js; this file is what a
// person sees and presses.

import { grow } from "./field.js";
import { words } from "./l10n.mjs";
import { listen, read } from "./microphone.js";
import { begun } from "./model.js";

const el = (id) => document.getElementById(id);
const paper = el("paper");
const record = el("record");
const pick = el("shape");
const KEEP = "ramble-text";
/** A press shorter than this starts a dictation that goes on by itself. */
const TAP = 400;
const RECIPES = ["bullets", "actionItems", "spec", "email", "post"];

const { languages, right, model } = await (await fetch(new URL("./page.json", import.meta.url))).json();
const say = words(await language());
/** How much of the model has come. */
let come = await begun(model);
document.documentElement.lang = say.language;
document.documentElement.dir = say.direction;
say.paint(document);
// The site has a page in each of these languages, and the English one at its root.
if (say.language !== "en") el("get-app").href += say.language;

async function language() {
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

/**
 * Starts worker.js. A worker that comes from a file has no policy but what its
 * server sends with it. One that comes from here has this page's own, so the
 * sound and the words are held by it too.
 */
function work() {
  const script = new Blob([`import ${JSON.stringify(new URL("./worker.js", import.meta.url))};`], { type: "text/javascript" });
  const worker = new Worker(URL.createObjectURL(script), { type: "module" });
  worker.onmessage = answered;
  return worker;
}

/** Asks worker.js for something and waits for the answer. */
function ask(job, details = {}, piece) {
  return new Promise((done, failed) => {
    const id = (count += 1);
    asked.set(id, { done, failed, piece });
    desk ??= work();
    desk.postMessage({ id, job, ...details });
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
let waiting = false;
let trouble = "";
/** The download gave up because nothing came. */
let offline = false;

const field = grow(el("field"), { size: "stage", seed: 7 });
const meadow = grow(el("meadow"), { size: "stage", seed: 7, hears: false });

let painting = 0;
function received(news) {
  come = news.received;
  waiting = news.waiting;
  // A fast line brings hundreds of pieces a second.
  painting ||= requestAnimationFrame(() => {
    painting = 0;
    paint();
  });
}

async function bring() {
  stage = "coming";
  trouble = "";
  offline = false;
  paint();
  try {
    await ask("bring", { model });
    stage = "ready";
  } catch (error) {
    // The model is here, and this computer has no room or no way to run it.
    stage = error.kind === "engine" ? "old" : "stopped";
    offline = error.kind === "connection";
    trouble =
      error.kind === "engine" ? ""
      : error.kind === "full" ? say.say("web.full", { size: say.size(model.size) })
      : error.kind === "connection" ? say.say("voice.stalled")
      : error.kind === "damaged" ? say.say("voice.damaged", { reason: "SHA-256" })
      : say.say("download.failed", { detail: error.message });
    // The words that were already said wait on, and are asked for again.
  }
  paint();
}
addEventListener("online", () => { if (offline) bring(); });

// ---- dictations -----------------------------------------------------------------

/** idle, starting, live, or stopping. */
let phase = "idle";
let ear = null;
let began = 0;
let press = 0;
let wish = "";
/** The browser is asking the person for the microphone. */
let asking = false;
/** Sound whose words are still to come. */
const takes = new Set();

async function begin() {
  if (phase !== "idle") return;
  phase = "starting";
  wish = "";
  asking = false;
  note("");
  paint();
  // Firefox before 131 does not know this question.
  navigator.permissions?.query({ name: "microphone" }).then(({ state }) => { asking = state === "prompt"; tell(); }, () => {});
  try {
    ear = await listen();
  } catch (error) {
    phase = "idle";
    paint();
    note(error.name === "NotAllowedError" ? say.say("web.blocked") : say.label("take.noMicrophone"));
    return;
  }
  phase = "live";
  began = performance.now();
  ear.lost(() => {
    finish();
    note(say.label("take.noMicrophone"));
  });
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
  // A touch of the button is not a dictation. Nor is it one when the key is
  // let go to answer the browser, which asks for the microphone.
  if (heard.sound.length < heard.rate * 0.3) {
    paint();
    if (!asking) note(say.say("web.silence"));
    return;
  }
  write({ ...heard, dictated: true });
}

/** Has the sound of `take` turned into words on the page. The sound stays until they are there. */
async function write(take) {
  takes.add(take);
  take.part = 0;
  paint();
  try {
    const { sound, rate, dictated } = take;
    const text = await ask("hear", { sound, rate, dictated }, (part) => { take.part = part; paint(); });
    takes.delete(take);
    if (text) put(text);
    paint();
    if (!text) note(say.say("web.silence"));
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
  el("heard").textContent = text;
  scrollTo(0, document.body.scrollHeight);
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

// Another tab has written, or cleared: both show the same words.
addEventListener("storage", (event) => {
  if (event.key !== KEEP) return;
  paper.value = event.newValue ?? "";
  plain = null;
  el("shape").value = "";
  cleared = "";
  paint();
});

/** Where the browser does not size a text field by its words. */
function fit() {
  if (CSS.supports("field-sizing", "content")) return;
  paper.style.height = "auto";
  paper.style.height = `${paper.scrollHeight}px`;
}

// ---- what is seen ---------------------------------------------------------------

let noted = "";
let noteEnds = 0;

/** Says one thing for a while, or until the next dictation. */
function note(text) {
  noted = text;
  clearTimeout(noteEnds);
  noteEnds = setTimeout(() => { noted = ""; tell(); }, 10_000);
  tell();
}

function clock() {
  const seconds = Math.floor((performance.now() - began) / 1000);
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
}

/** What is going on, and how far it is. */
function news() {
  if (phase === "live") return [say.label("take.listening"), clock()];
  if (phase === "starting") return [say.label(asking ? "take.microphonePermission" : "take.starting")];
  if (phase === "stopping") return [say.label("take.writing")];
  if (noted) return [noted];
  if (stage === "coming" && paper.value) {
    // Beside the words of an earlier visit this line says how far the model is.
    if (come >= model.size) return [say.label("try.almostReady")];
    return [say.label(waiting ? "voice.stalled" : "meetings.waitingForModel"), say.progress(come, model.size)];
  }
  if (takes.size && stage !== "ready") return [say.label("meetings.waitingForModel")];
  if (takes.size) {
    const [{ part }] = takes;
    return [say.label("take.writing"), part ? say.number(part, { style: "percent" }) : ""];
  }
  if (stage === "ready" && paper.value && document.activeElement !== paper) return [say.say("stage.headline", { key: say.label("web.space") })];
  return [""];
}

function tell() {
  const [doing, far = ""] = news();
  // A screen reader says what is going on once, and does not count along.
  if (el("doing").textContent !== doing) el("doing").textContent = doing;
  if (el("far").textContent !== far) el("far").textContent = far;
}

function show(node, seen) {
  node.hidden = !seen;
}

function paint() {
  document.body.dataset.stage = stage;
  const written = Boolean(paper.value);
  show(el("sheet"), written);
  // The words of an earlier visit are here before the model is.
  const talks = stage === "ready" || stage === "coming";
  show(el("hello"), stage !== "opening" && !(written && talks));
  pick.options[0].textContent = say.label(plain === null ? "shape.title" : "shape.original");
  if (written) fit();

  const headline = el("headline");
  if (talks) {
    const key = Object.assign(document.createElement("kbd"), { className: "key", textContent: say.label("web.space") });
    say.into(headline, "stage.headline", { key });
  } else {
    headline.textContent = say.say(stage === "old" ? "web.old" : "welcome.gesture");
  }
  el("lead").textContent = stage === "old" ? trouble : say.say(stage === "phone" ? "web.phone" : "web.private");
  show(el("download"), stage === "away");
  show(el("again"), stage === "stopped");
  show(el("app-store"), stage === "phone" && !/Android/.test(navigator.userAgent));
  show(el("google-play"), stage === "phone" && /Android/.test(navigator.userAgent));
  show(el("choose"), stage === "ready" && !cleared);
  show(el("undo"), !written && Boolean(cleared));
  el("small").textContent =
    stage === "away" ? say.say("web.model", { size: say.size(model.size) })
    : stage === "coming" && come >= model.size ? say.label("try.almostReady")
    : stage === "coming" ? say.say(waiting ? "voice.stalledProgress" : "web.coming", { progress: say.progress(come, model.size) })
    : stage === "stopped" ? trouble
    : "";

  // The field is the whole page while it writes. When that takes long, the
  // words that are here already come back.
  const [first] = takes;
  const writing = Boolean(first) && stage === "ready" && !(written && first.part && first.part < 1);
  document.body.classList.toggle("busy", phase !== "idle" || writing);
  document.body.classList.toggle("written", written);
  record.dataset.phase = phase === "live" || phase === "starting" ? "live" : "idle";
  show(record, talks);
  record.setAttribute("aria-label", say.label(phase === "live" || phase === "starting" ? "meetings.stop" : "nav.dictate"));
  field.phase(phase === "live" ? "listening" : writing ? "writing" : "resting");
  // A picture that nobody sees does not move.
  if (written) meadow.clear();
  else meadow.phase(phase === "idle" && !writing && !alone ? "listening" : "paused");
  tell();
}

// ---- hands ----------------------------------------------------------------------

function down() {
  if (record.hidden) return;
  if (phase === "idle") {
    press = performance.now();
    begin();
  } else {
    press = 0;
    finish();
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

// The reeds come to rest a minute after the last hand: a page that is left
// open costs nothing.
let alone = false;
let leaving = 0;
function stir() {
  clearTimeout(leaving);
  leaving = setTimeout(() => { alone = true; paint(); }, 60_000);
  if (!alone) return;
  alone = false;
  paint();
}
for (const event of ["pointermove", "pointerdown", "keydown", "focus"]) addEventListener(event, stir);
stir();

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

el("download").onclick = () => {
  // So that the browser does not drop the model when the disk gets full.
  navigator.storage.persist?.().catch(() => {});
  bring();
};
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
} else if (!(await navigator.storage.getDirectory().catch(() => null))) {
  // Firefox keeps no files for a private window.
  stage = "old";
  trouble = say.say("web.storage");
} else if (come) {
  // The model is here. Or a part of it is, and the rest was asked for.
  bring();
} else {
  stage = "away";
}
paint();
