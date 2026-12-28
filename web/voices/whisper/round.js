// The whisper round: somebody reads a little aloud, whispers ten sentences to
// their MacBook, and sends one file. The recordings compare dictation apps and
// teach nothing, so they have papers, a store and a file name of their own.

import { el, pill, question } from "../dom.js";
import { stage } from "../game/stage.js";
import * as keep from "../keep.js";
import { measure } from "../loud.js";
import { open } from "../microphone.js";
import { farewell, filled, give, pack, way } from "../parcel.js";
import { nameOf } from "../plan.js";
import { listenFor, wrong } from "./pitch.js";

const json = async (path) => (await fetch(new URL(path, import.meta.url))).json();
const [words, place] = await Promise.all([json("words.json"), json("../place.json")]);
const say = (id, values = {}) => filled(words[id], values);

const LANGUAGE = "en";
const ROUND = "whisper";
/** What a MacBook calls the microphone that is built into it, older ones without its name. */
const OWN = /macbook|^(built-in|internal) microphone/i;
/** The last press is still in the air when a new take could begin. */
const SETTLE = 450;
/** So often a sentence is asked for again. Then it stays as it is, and the file says so. */
const PATIENCE = 2;

const isMacBook = /Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints <= 1;
const page = document.getElementById("page");
const foot = document.getElementById("foot");
const corner = document.getElementById("corner");
/** A whisper is a light wind, so it counts for more here than a voice does elsewhere. */
const field = stage(document.getElementById("stage"), { wind: () => Math.min(1, (ear?.level() ?? 0) * 2), loudOf: () => 0 });

let me = null;
let ear = null;
let running = null; // the take that is spoken now
let shown = 0;
let awake = null;

/** Shows one thing. "grows" has the reeds at the foot, "reads" is a page to read. */
function show(look, { inside, acts = [], small = "", right = null }) {
  shown += 1;
  document.body.className = `window ${look}`;
  field.rest(look !== "grows");
  page.replaceChildren(...inside.filter(Boolean));
  foot.replaceChildren(...[acts.length ? el("div", { class: "acts" }, acts) : null, el("p", { class: "small", role: "status" }, small)].filter(Boolean));
  corner.replaceChildren(...[right].filter(Boolean));
  scrollTo(0, 0);
  if (look !== "reads" && shown > 1) foot.querySelector(".is-ink")?.focus({ preventScroll: true });
}
const small = (text) => { foot.querySelector(".small").textContent = text; };

// The space bar and the arrow press what is black, wherever the keyboard is.
addEventListener("keydown", (event) => {
  if (event.repeat || !["Space", "ArrowRight"].includes(event.code) || event.target.closest?.("input, button, .menu")) return;
  event.preventDefault();
  foot.querySelector(".is-ink:not(:disabled)")?.click();
});

// ---------- what there is to read ----------

/** Everything a person reads, in order. */
const steps = () => [["aloud", words.aloud], ["lesson", words.lesson], ...words.sets[me.set].map((text) => ["whisper", text])]
  .map(([kind, text], at) => ({ kind, text, at, name: nameOf(LANGUAGE, text) }));
const ready = async () => (await keep.takes()).filter(({ state }) => state === "ready").sort((one, two) => one.at - two.at);

// ---------- the pages before ----------

const button = (id, then) => pill(say(id), then, "is-ink");

async function front() {
  const isBegun = (await ready()).length > 0;
  show("grows", {
    inside: [el("h1", {}, say("front")), el("p", { class: "say" }, say("frontText")), el("p", { class: "how" }, say("frontHow"))],
    acts: [button(isBegun ? "goOn" : "begin", me.signed ? before : paper)],
  });
}

const values = () => ({ ...words.blank, ...Object.fromEntries(Object.entries(place[LANGUAGE] ?? {}).filter(([, value]) => value)) });

/** One paper, one tick that is needed and one that is free. */
function paper() {
  const known = values();
  const input = el("input", { class: "well", name: "name", autocomplete: "name", placeholder: say("name"), "aria-label": say("name"), maxlength: 120 });
  const [agree, publish] = [0, 1].map(() => el("input", { type: "checkbox" }));
  const hint = el("p", { class: "hint", role: "status" });
  async function sign(event) {
    event.preventDefault();
    const name = input.value.trim().replace(/\s+/g, " ");
    if (name.length < 3) { hint.textContent = say("nameMissing"); return input.focus(); }
    if (!agree.checked) { hint.textContent = say("agreeMissing"); return agree.focus(); }
    const parts = [...words.paper.parts.map((part) => part.join(". ")), say("agree"), ...(publish.checked ? [say("publish")] : [])];
    const text = filled(parts.join("\n\n"), known);
    me.signed = { version: words.version, language: LANGUAGE, name, publish: publish.checked, documents: [{ id: "comparison", title: words.paper.title, text, time: new Date().toISOString() }] };
    await keep.savePerson(me);
    before();
  }
  show("reads", {
    inside: [
      el("p", { class: "say" }, say("paperLead")),
      el("article", { class: "paper" }, el("h2", {}, words.paper.title), words.paper.parts.map(([head, text]) => el("section", {}, el("h3", {}, head), el("p", {}, filled(text, known))))),
      el("hr"),
      el("form", { class: "signs", onsubmit: sign }, input, el("label", { class: "tick" }, agree, say("agree")), el("label", { class: "tick" }, publish, say("publish")), hint, el("button", { class: "pill is-ink" }, say("sign"))),
    ],
    right: pill("Back", front, "is-quiet"),
  });
}

function before() {
  show("grows", { inside: [el("h1", {}, say("readyTitle")), el("p", { class: "say" }, say("readyText"))], acts: [button("ready", next)] });
}

// ---------- the microphone ----------

async function stayAwake(on) {
  if (!on) { awake?.release().catch(() => {}); awake = null; return; }
  try { awake ??= await navigator.wakeLock?.request("screen"); } catch { awake = null; }
  awake?.addEventListener("release", () => { awake = null; }, { once: true });
}
document.addEventListener("visibilitychange", () => { if (!document.hidden && ear) stayAwake(true); });

function closeEar() {
  ear?.close();
  ear = null;
  field.live(false);
  stayAwake(false);
}

/** Opens the MacBook's own microphone. Says false when a page about that is shown instead. */
async function listening() {
  if (ear) return true;
  const asked = shown;
  small(say("opening"));
  foot.querySelector(".is-ink").disabled = true;
  try {
    const next = await open({ lost: paused, own: OWN });
    if (asked !== shown) { next.close(); return false; }
    ear = next;
  } catch (error) {
    console.error(error);
    problem({ NotAllowedError: "blocked", SecurityError: "blocked", NotFoundError: "noMicrophone", OtherMicrophone: "otherMicrophone" }[error.name] ?? "broken");
    return false;
  }
  navigator.storage?.persist?.().catch(() => {});
  stayAwake(true);
  field.live(true);
  return true;
}

function problem(id) {
  leave();
  show("grows", { inside: [el("h1", {}, say(id))], acts: [button("tryAgain", next)], right: pill(say("stop"), front, "is-quiet") });
}

/** The microphone went away by itself, or the person stopped: the sentence is read again. */
function paused() {
  leave();
  show("grows", { inside: [el("h1", {}, say("paused")), el("p", { class: "say" }, say("pausedText"))], acts: [button("resume", next)] });
}

function leave() {
  const take = running;
  running = null;
  closeEar();
  if (take) discard(take);
}

async function discard(take) {
  await take.leave();
  await keep.drop(take.record.id).catch(() => {});
}

// ---------- whispering ----------

function begin(step, asked) {
  const record = {
    id: crypto.randomUUID(), state: "open", version: 1, app: "web", round: ROUND, set: me.set, language: LANGUAGE,
    time: new Date().toISOString(), device: "mac", ...ear.shape, noise: { kind: "none" }, ...step, asked,
  };
  const written = keep.saveTake(record);
  const take = ear.begin(async (piece, turn) => { await written; await keep.savePiece(record.id, turn, piece); });
  take.record = record;
  take.written.push(written);
  written.catch(() => {});
  return take;
}

/** Ends a take and says what was wrong with it, or null. Only a good one is kept. */
async function finish(take) {
  await take.end();
  const { record } = take;
  const samples = new Int16Array(await new Blob(await keep.pieces(record.id)).arrayBuffer());
  const heard = listenFor(Float32Array.from(samples, (sample) => sample / 32_768), record.rate);
  // Nobody whispers 32 letters a second. This is about time, never about words.
  let trouble = take.seconds < record.text.length / 32 ? "early" : wrong(heard);
  if (record.kind === "aloud" && trouble === "voice") trouble = null;
  if (trouble && record.asked < PATIENCE) { await keep.drop(record.id); return trouble; }
  const round = (value) => Math.round(value * 100) / 100;
  const { voice, room, spoken } = measure(take.levels);
  await keep.saveTake({
    ...record, state: "ready", seconds: round(take.seconds), pitched: heard.pitched === null ? null : round(heard.pitched), above: round(heard.above),
    loudness: { voice: round(voice), room: round(room), spoken: round(spoken), clipped: Math.round(take.peaks * 1e6) / 1e6 }, ...(trouble ? { trouble } : {}),
  });
  return null;
}

/** The first page that isn't read yet, or the end. */
async function next() {
  const had = new Set((await ready()).map(({ at }) => at));
  const step = steps().find(({ at }) => !had.has(at));
  if (!step) { closeEar(); return sending(); }
  if (await listening()) reading(step, 0);
}

function reading(step, asked, trouble = null) {
  const done = button("next", finished);
  done.disabled = true;
  show("grows", {
    inside: [el("p", { class: "how" }, say(`${step.kind}How`)), el("p", { class: "words" }, step.text), el("p", { class: "hint", role: "status" }, trouble ? say(trouble) : "")],
    acts: [done], small: say("step", { n: step.at + 1, of: steps().length }), right: pill(say("stop"), paused, "is-quiet"),
  });
  const mine = shown;
  setTimeout(() => {
    if (mine !== shown || !ear) return;
    running = begin(step, asked);
    done.disabled = false;
    done.focus({ preventScroll: true });
  }, SETTLE);

  async function finished() {
    const take = running;
    if (!take) return;
    running = null;
    done.disabled = true;
    try {
      const wrongWith = await finish(take);
      if (mine !== shown) return;
      if (wrongWith) reading(step, asked + 1, wrongWith);
      else next();
    } catch (error) {
      console.error(error);
      await keep.drop(take.record.id).catch(() => {});
      problem(error?.name === "QuotaExceededError" ? "full" : "broken");
    }
  }
}

// ---------- sending ----------

async function sending() {
  const takes = await ready();
  me.files = (me.files ?? 0) + 1;
  await keep.savePerson(me);
  const parcel = await pack({ person: me.id, number: me.files, signed: me.signed, isTry: place.try, takes, before: [], soundOf: keep.pieces, round: ROUND });
  const isShared = way(parcel) === "share";
  const send = button(isShared ? "send" : "save", async () => {
    const how = await give(parcel, say("save")).catch(() => { small(say("broken")); });
    if (!how) return;
    me.sent = new Date().toISOString();
    await keep.savePerson(me);
    thanks(how === "save" ? say("savedText", { file: parcel.name }) : say("sharedText"));
  });
  show("grows", {
    inside: [el("h1", {}, say("doneTitle")), el("p", { class: "say" }, say(isShared ? "sendShare" : "sendSave"))],
    acts: [send], small: say("size", { n: Math.max(1, Math.round(parcel.size / 1e6)) }), right: erase(),
  });
}

function thanks(text) {
  show("grows", { inside: [el("h1", {}, say("thanks")), text ? el("p", { class: "say" }, text) : null], acts: [pill(say("again"), sending)], right: erase() });
}

const erase = () => {
  const word = pill(say("delete"), () => question(word, { title: say("deleteSure"), text: say("deleteText"), yes: say("deleteYes"), no: say("deleteNo") }, async () => {
    // Who has a file has sent it, or may have: the note goes to everybody.
    const note = farewell(me.id, ROUND);
    await keep.forget();
    me = fresh();
    await keep.savePerson(me);
    const isShared = way(note) === "share";
    show("grows", {
      inside: [el("h1", {}, say("noteTitle")), el("p", { class: "say" }, say("noteText"))],
      acts: [pill(say("done"), front), button(isShared ? "noteSend" : "noteSave", () => give(note, say("save")).catch(() => small(say("broken"))))],
    });
  }), "is-quiet");
  return word;
};

// ---------- the beginning ----------

/** Which ten sentences: the link may say it (#a to #d), else chance does. */
const fresh = () => {
  const sets = Object.keys(words.sets);
  const asked = location.hash.slice(1);
  return { id: crypto.randomUUID(), set: sets.includes(asked) ? asked : sets[Math.floor(Math.random() * sets.length)] };
};

async function start() {
  if (!isMacBook) return show("grows", { inside: [el("h1", {}, say("needsMac")), el("p", { class: "say" }, say("needsMacText"))] });
  keep.named("ramble-whispers");
  me = (await keep.person()) ?? fresh();
  await keep.savePerson(me);
  // Nobody could send from here, or take it back.
  if (!keep.lasts()) return show("grows", { inside: [el("h1", {}, say("forgets")), el("p", { class: "say" }, say("forgetsText"))] });
  // A take that a page left open when it died is whispered again.
  for (const take of await keep.takes()) if (take.state === "open") await keep.drop(take.id);
  if (me.sent) thanks("");
  else front();
}

start().catch((error) => {
  console.error(error);
  show("grows", { inside: [el("h1", {}, say("broken"))], acts: [button("tryAgain", () => location.reload())] });
});
