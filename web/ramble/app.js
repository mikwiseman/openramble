// Ramble in a tab: hold Space or the red button, talk, and the words stand on
// the page. The engine and the model work in worker.js; this file is what a
// person sees and presses.

import { grow } from "./field.js";
import { words } from "./l10n.mjs";
import { listen, read } from "./microphone.js";
import { begun, keeps } from "./model.js";

const el = (id) => document.getElementById(id);
const paper = el("paper");
const record = el("record");
const pick = el("shape");
const KEEP = "ramble-text";
/** Beside it, the words that a shape was made from. */
const ASIDE = "ramble-first";
/** A press shorter than this starts a dictation that goes on by itself. */
const TAP = 400;
const RECIPES = ["bullets", "actionItems", "spec", "email", "post"];

const facts = async (how) => (await fetch(new URL("./page.json", import.meta.url), how)).json();
const { languages, right, model, build } = await facts();
const say = words(await language());
/** How much of the model has come. */
let come = await begun(model);
/** This window has a place for files. */
const lasting = await keeps();
document.documentElement.lang = say.language;
document.documentElement.dir = say.direction;
say.paint(document);
document.title = say.say("web.title");
document.querySelector("meta[name=description]").content = say.say("web.private");
// The site has a page in each of these languages, and the English one at its root.
if (say.language !== "en") for (const link of document.querySelectorAll(".home")) link.href += say.language;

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
  // Its file did not come, or something in it went wrong for good.
  const gone = () => { if (worker === desk) lose(); };
  worker.onerror = worker.onmessageerror = gone;
  // Its first word says that the file is here. A server may never answer.
  const silence = setTimeout(gone, 60_000);
  worker.onmessage = (news) => {
    clearTimeout(silence);
    answered(news);
  };
  return worker;
}

/** Lets the desk go with everything that is open on it. The next question starts another. */
function lose() {
  desk?.terminate();
  desk = null;
  const open = [...asked.values()];
  asked.clear();
  if (stage === "ready") stop(new Error("the desk is gone"));
  for (const { failed } of open) failed(new Error("the desk is gone"));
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
  // The last word of a desk that was let go.
  if (!waiting) return;
  if (data.what === "piece") return waiting.piece?.(data.part);
  asked.delete(data.id);
  if (data.what === "done") waiting.done(data.answer);
  else waiting.failed(Object.assign(new Error(data.detail), { kind: data.kind }));
}

// ---- the model ------------------------------------------------------------------

/** opening, away, coming, ready, stopped; or old and phone, where it never comes. */
let stage = "opening";
let waiting = false;
/** What went wrong, when the page has stopped: the id of its words. */
let trouble = "";
const TROUBLES = { connection: "web.unreached", busy: "web.busy", damaged: "web.damaged", full: "web.full", memory: "web.memory" };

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
  paint();
  try {
    await ask("bring", { model });
    stage = "ready";
    // What could not be written before is written now.
    for (const again of el("failed").querySelectorAll("li:not(.by-hand) button")) again.click();
  } catch (error) {
    stop(error);
    // Any other trouble is the desk's own, and it would have it again.
    if (!["connection", "busy", "damaged", "full"].includes(error.kind)) lose();
  }
  paint();
}

/** Says why there is no model. Words that were already said wait on, and are asked for again. */
function stop({ kind }) {
  stage = "stopped";
  trouble = TROUBLES[kind] ?? "web.broken";
  paint();
}

/**
 * Asks for the model when a person wants it, which may be long after the page
 * was opened. The site can have a new page by then, and an old page does not
 * know a new engine: the page starts again, unless sound would be lost.
 */
async function get() {
  note("");
  const now = await facts({ cache: "no-cache", signal: AbortSignal.timeout(5000) }).catch(() => ({ build }));
  // A second press, or a recording that was tried again, was quicker.
  if (stage !== "away" && stage !== "stopped") return;
  if (now.build !== build && !unwritten()) location.reload();
  else bring();
}
addEventListener("online", () => { if (trouble === TROUBLES.connection) bring(); });

// ---- dictations -----------------------------------------------------------------

/** idle, starting, live, or stopping. */
let phase = "idle";
let ear = null;
let began = 0;
let press = 0;
let wish = "";
/** The next press came while the microphone was still closing. */
let next = false;
/** The browser is asking the person for the microphone. */
let asking = false;
/** Sound whose words are still to come. */
const takes = new Set();
/** There is sound that would be lost with the page. */
const unwritten = () => phase === "live" || phase === "stopping" || takes.size > 0 || el("failed").children.length > 0;

async function begin() {
  if (phase === "stopping") next = true;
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
  if (phase === "stopping") next = false;
  if (phase !== "live") return;
  phase = "stopping";
  paint();
  const heard = await ear.stop();
  ear = null;
  phase = "idle";
  // A touch of the button is not a dictation. Nor is it one when the key is
  // let go to answer the browser, which asks for the microphone.
  if (heard.sound.length >= heard.rate * 0.3) {
    write({ ...heard, dictated: true });
  } else {
    paint();
    if (!asking) note(say.say("web.silence"));
  }
  if (!next) return;
  next = false;
  begin();
}

/** Has the sound of `take` turned into words on the page. The sound stays until they are there. */
async function write(take) {
  takes.add(take);
  take.part = 0;
  paint();
  try {
    const { sound, rate, dictated } = take;
    const text = await ask("hear", { sound, rate, dictated }, (part) => {
      // After the last piece the words are here in a moment.
      if (part < 1) take.part = part;
      paint();
    });
    takes.delete(take);
    if (text) put(text);
    paint();
    if (!text) note(say.say("web.silence"));
  } catch {
    takes.delete(take);
    // The engine broke on this very sound, and may be broken for the next one
    // too: another one starts. It hears this again only when a hand asks, or a
    // sound that breaks every engine would go round for ever.
    const broke = stage === "ready";
    keepForAnotherTry(take, broke && lasting);
    if (broke) lose();
    // Elsewhere the model has to be downloaded again, and a person says when.
    if (broke && lasting) bring();
    paint();
  }
}

function keepForAnotherTry(take, byHand) {
  const row = document.createElement("li");
  row.classList.toggle("by-hand", byHand);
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

/** Writes the words of one file after another. A long one takes seconds to read, and that is seen too. */
async function open(files) {
  // What was said of the last file is not for these.
  note("");
  for (const file of files) {
    const take = { dictated: false };
    takes.add(take);
    paint();
    try {
      Object.assign(take, await read(file));
    } catch {
      takes.delete(take);
      paint();
      note(say.say("web.unreadable"));
      continue;
    }
    await write(take);
  }
}

function meter() {
  if (phase !== "live") return;
  const level = ear.level();
  field.level(level);
  tell();
  // While no voice is heard the reeds only breathe, and need no more than this.
  if (level < 0.01) setTimeout(meter, 50);
  else requestAnimationFrame(meter);
}

// ---- the sheet ------------------------------------------------------------------

/** The words before they were given a shape, while nobody has changed them since. */
let plain = null;
/** The same words, once somebody has: Undo puts them back above the others. */
let first = "";
/** What was cleared last. Words that come later do not take it away. */
let cleared = "";
const together = (...parts) => parts.filter(Boolean).join("\n\n");

function keep() {
  try {
    if (paper.value) localStorage.setItem(KEEP, paper.value);
    else localStorage.removeItem(KEEP);
    if (paper.value && (first || plain !== null)) localStorage.setItem(ASIDE, JSON.stringify({ first, plain, recipe: pick.value }));
    else localStorage.removeItem(ASIDE);
  } catch {
    // A private window keeps nothing. The words are on the page.
  }
}

/** Has on the page what this browser keeps of it. */
function recall() {
  let aside = null;
  try {
    paper.value = localStorage.getItem(KEEP) ?? "";
    aside = JSON.parse(localStorage.getItem(ASIDE));
  } catch {
    // A private window has nothing to bring back.
  }
  ({ first, plain, recipe: pick.value } = aside ?? { first: "", plain: null, recipe: "" });
}

/** Adds words at the end. Whoever is writing in the middle stays there. */
function put(text) {
  const typing = document.activeElement === paper;
  // New words go to the ones that were said, not to the shape that was made of them.
  if (plain !== null && !typing) {
    paper.value = plain;
    plain = null;
  }
  const end = (typing ? paper.value : paper.value.trimEnd()).length;
  paper.setRangeText(end ? `\n\n${text}` : text, end, paper.value.length, typing ? "preserve" : "end");
  changed();
  el("heard").textContent = text;
  if (!typing) scrollTo(0, document.body.scrollHeight);
}

function changed() {
  if (plain !== null) first = together(first, plain);
  plain = null;
  pick.value = "";
  keep();
  paint();
}

async function shape(recipe) {
  const seen = paper.value;
  const from = plain ?? seen;
  const shaped = recipe ? await ask("shape", { words: from, recipe: RECIPES.indexOf(recipe) }).catch(() => null) : from;
  // New words came meanwhile, or somebody changed these, or wants another shape.
  if (paper.value !== seen || pick.value !== recipe) return;
  paper.value = shaped ?? from;
  plain = recipe && shaped !== null ? from : null;
  if (shaped === null) {
    pick.value = "";
    note(say.say("web.broken"));
  }
  keep();
  paint();
}

// Another tab has written, or cleared: both show the same words.
addEventListener("storage", (event) => {
  // No key: everything of this site was cleared.
  if (event.key !== null && event.key !== KEEP && event.key !== ASIDE) return;
  if (event.key === null) cleared = "";
  recall();
  paint();
});

/** Where the browser does not size a text field by its words. */
function fit() {
  if (CSS.supports("field-sizing", "content")) return;
  paper.style.height = "auto";
  paper.style.height = `${paper.scrollHeight}px`;
}
addEventListener("resize", () => { if (paper.value) fit(); });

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
  if (stage === "ready" && paper.value && !types(document.activeElement)) return [say.say("stage.headline", { key: say.label("web.space") })];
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
  el("lead").textContent = stage === "old" ? "" : say.say(stage === "phone" ? "web.phone" : "web.private");
  show(el("download"), stage === "away");
  show(el("again"), stage === "stopped");
  el("again").textContent = say.label(trouble === TROUBLES.damaged ? "voice.download" : "voice.retry");
  show(el("the-app"), stage === "old");
  show(el("get-app"), stage !== "old" && stage !== "phone");
  show(el("app-store"), stage === "phone" && !/Android/.test(navigator.userAgent));
  show(el("google-play"), stage === "phone" && /Android/.test(navigator.userAgent));
  show(el("choose"), stage === "ready" && !cleared && !first);
  show(el("undo"), !written && Boolean(cleared || first));
  show(el("restore"), Boolean(cleared || first));
  el("small").textContent =
    stage === "away" ? say.say(lasting ? "web.model" : "web.storage", { size: say.size(model.size) })
    : stage === "coming" && come >= model.size ? say.label("try.almostReady")
    : stage === "coming" ? say.say(waiting ? "voice.stalledProgress" : "web.coming", { progress: say.progress(come, model.size) })
    : stage === "stopped" ? say.say(trouble, { size: say.size(model.size) })
    : "";

  // The field is the whole page while it writes. When that takes long, the
  // words that are here already come back, and nobody who writes there loses them.
  const [take] = takes;
  const writing = Boolean(take) && stage === "ready" && !(written && (take.part || document.activeElement === paper));
  document.body.classList.toggle("busy", phase !== "idle" || writing);
  document.body.classList.toggle("written", written);
  record.dataset.phase = phase === "live" || phase === "starting" ? "live" : "idle";
  // What is being said goes on, whatever happens to the desk.
  show(record, talks || phase !== "idle");
  record.setAttribute("aria-label", say.label(phase === "live" || phase === "starting" ? "meetings.stop" : "nav.dictate"));
  field.phase(phase === "live" ? "listening" : writing ? "writing" : "resting");
  // A picture that nobody sees does not move.
  if (written) meadow.clear();
  else meadow.phase(phase === "idle" && !writing && !alone ? "listening" : "paused");
  tell();
}

// ---- hands ----------------------------------------------------------------------

// By the clock of the hand: the page may be busy when it hears of it.
function down({ timeStamp }) {
  // Before the model is asked for, and after it did not come.
  if (record.hidden) return note(stage === "away" ? say.label("voice.missing") : say.say(trouble, { size: say.size(model.size) }));
  if (phase === "idle" || phase === "stopping") {
    press = timeStamp;
    begin();
  } else {
    press = 0;
    finish();
  }
}
function up({ timeStamp }) {
  if (!press) return;
  const held = timeStamp - press;
  press = 0;
  if (held >= TAP) finish();
}

record.addEventListener("pointerdown", (event) => {
  if (!event.isPrimary || event.button !== 0) return;
  record.setPointerCapture(event.pointerId);
  down(event);
});
for (const event of ["pointerup", "pointercancel"]) record.addEventListener(event, up);
// A screen reader presses without a pointer.
record.addEventListener("click", (event) => {
  if (event.detail === 0 && event.pointerType !== "mouse") {
    down(event);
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

/** The chooser was opened with the mouse, and the keyboard has not come to it since. */
let clicked = false;
/** Whether Space is for `node` and not for the voice. A chooser that the mouse opened has had its use. */
const types = (node) => node?.closest?.("textarea, input, select, button:not(#record)") && !(node === pick && clicked);
/** A key by its place, which is the same in every layout. Some keyboards on a screen say only what it types. */
const named = ({ code, key }) => code || (key === " " ? "Space" : key);
/** The letter pressed with Ctrl or Cmd alone, as in the desktop app: on a Russian keyboard Ctrl+Z is Ctrl+Я. */
function letterOf(event) {
  if (!(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey) return "";
  return (/^[a-z]$/i.test(event.key) ? event.key : named(event).replace(/^Key/, "")).toLowerCase();
}
/** The key that is held to talk, while it is. */
let held = "";
addEventListener("keydown", (event) => {
  const key = named(event);
  if (key !== "Space") clicked = false;
  if (event.key === "Escape") {
    // The microphone closes, and what was said is written: nothing on the page
    // tells that a key would throw it away.
    press = 0;
    finish();
    if (types(document.activeElement)) document.activeElement.blur();
  }
  // What was cleared comes back. The text field has an undo of its own.
  if (letterOf(event) === "z" && (cleared || first) && event.target !== paper && !document.body.classList.contains("busy")) {
    event.preventDefault();
    undo();
  }
  // Enter on the red button is held too: a key that is down presses a button again and again.
  const talks = key === "Space" || (event.target === record && /Enter$/.test(key));
  if (!talks || event.ctrlKey || event.altKey || event.metaKey || types(event.target)) return;
  // Where Ramble never runs, the key is the browser's.
  if (stage === "old" || stage === "phone") return;
  event.preventDefault();
  if (event.repeat) return;
  if (event.target === pick) pick.blur();
  held = key;
  down(event);
});
// Wherever the focus is by then: Tab can move it while the key is down. And a
// Mac does not tell that a key was let go while Cmd was down.
addEventListener("keyup", (event) => {
  if (!held || (named(event) !== held && event.key !== "Meta")) return;
  held = "";
  event.preventDefault();
  up(event);
});
// The key is let go in another window: nobody would hear of it. However short
// the press was, it does not go on by itself, for a window that nobody looks at.
// Only the browser's question for the microphone may have taken the focus.
addEventListener("blur", (event) => {
  held = "";
  if (phase === "starting" && asking) return up(event);
  if (press) finish();
  press = 0;
});

el("download").onclick = () => {
  // So that the browser does not drop the model when the disk gets full.
  if (lasting) navigator.storage.persist?.().catch(() => {});
  get();
};
el("again").onclick = get;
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
addEventListener("focusin", tell);
addEventListener("focusout", (event) => { if (!event.relatedTarget) tell(); });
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
  copied();
};
function copied() {
  el("copy").textContent = say.label("history.copied");
  setTimeout(() => { el("copy").textContent = say.label("history.copy"); }, 1600);
}
// The copy keys, with nothing selected or with the whole page, buttons and all:
// what is meant is the words. The browser copies any other selection itself.
addEventListener("copy", (event) => {
  const chosen = getSelection();
  if (!paper.value || document.activeElement === paper || document.body.classList.contains("busy")) return;
  if (String(chosen) && !chosen.containsNode(paper)) return;
  event.clipboardData.setData("text/plain", paper.value);
  event.preventDefault();
  copied();
});
el("clear").onclick = () => {
  cleared = together(first, plain ?? paper.value);
  paper.value = first = "";
  plain = null;
  changed();
};
function undo() {
  paper.value = together(cleared, first, plain ?? paper.value);
  cleared = first = "";
  plain = null;
  changed();
}
el("undo").onclick = el("restore").onclick = undo;
pick.append(new Option(say.label("shape.title"), "", true), ...RECIPES.map((recipe) => new Option(say.label(`shape.${recipe}`), recipe)));
pick.onpointerdown = () => { clicked = true; };
pick.onchange = () => {
  shape(pick.value);
  if (clicked) pick.blur();
};

// Safari can keep the engine's memory for every page that a tab has left, more
// than 500 MB each time. So the desk goes while the page is still here, as soon
// as it is being left, and ends the engine's threads first.
function leave() {
  const left = new Int32Array(new SharedArrayBuffer(4));
  desk.postMessage({ job: "leave", left });
  return left;
}
addEventListener("beforeunload", (event) => {
  if (unwritten()) return event.preventDefault();
  // A window that keeps no files has the model nowhere else.
  if (!desk || stage !== "ready" || !lasting) return;
  leave();
  const old = desk;
  desk = null;
  // Whoever stops the browser on its way stays here.
  setTimeout(() => {
    old.terminate();
    bring();
  }, 3000);
});
// What was still busy has this moment, and none once this handler returns.
addEventListener("pagehide", () => {
  if (!desk) return;
  const left = leave();
  const end = performance.now() + 100;
  while (!Atomics.load(left, 0) && performance.now() < end);
});
// A page that comes back from its history starts again, but not without what was said.
addEventListener("pageshow", ({ persisted }) => {
  if (!persisted) return;
  if (!unwritten()) return location.reload();
  lose();
  bring();
});

// ---- the beginning ---------------------------------------------------------------

const phone = navigator.userAgentData?.mobile ?? (/iPhone|iPad|Android/.test(navigator.userAgent) || (/Mac/.test(navigator.platform) && navigator.maxTouchPoints > 1));
const SIMD = [0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 10, 1, 8, 0, 65, 0, 253, 15, 253, 98, 11];

recall();
if (phone) {
  stage = "phone";
} else if (!crossOriginIsolated || !globalThis.SharedArrayBuffer || !WebAssembly.validate(new Uint8Array(SIMD))) {
  stage = "old";
} else if (come) {
  // The model is here. Or a part of it is, and the rest was asked for.
  bring();
} else {
  stage = "away";
}
paint();
