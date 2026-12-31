// The whisper round: somebody whispers ten sentences to their MacBook, first
// alone and then beside two voices from a phone, and sends one file. Its three
// microphones listen, and its camera films the lips. The recordings compare
// dictation apps and teach nothing, so they have papers, a store and a file name
// of their own.

import { el, pill, question } from "../dom.js";
import * as keep from "../keep.js";
import { FRAME, measure } from "../loud.js";
import { open } from "../microphone.js";
import { farewell, filled, give, pack } from "../parcel.js";
import { cut, film, forgetFiles, isMacApp } from "../shell.js";
import { mirror } from "./mirror.js";
import { listenFor, wrong } from "./pitch.js";
import { GONE, middle, placeOf, stepsOf } from "./rooms.js";

const answer = (path) => fetch(new URL(path, import.meta.url));
const [words, place] = await Promise.all(["words.json", "../place.json"].map(async (path) => (await answer(path)).json()));
const say = (id, values = {}) => filled(words[id], values);

const LANGUAGE = "en";
const ROUND = "whisper";
/** So many seconds the person says nothing, while the talkers go on. */
const SILENCE = 30;
/** So many seconds a sample lasts at least. Ramble judges it in pieces of 3.5 seconds and needs four good ones. */
const SAMPLE = 20;
/** So many seconds a take lasts at most. Whoever is still silent then has gone away, and a film of five minutes is too large for the other Mac. */
const LONGEST = 120;
const isSample = ({ kind }) => ["aloud", "lesson"].includes(kind);
/** What the person sends to their phone, and what it is called there. */
const [TALKERS, ON_PHONE] = ["colleagues.mp3", "two-voices.mp3"];
/** So many seconds of the two alone say how loud they are: they never pause longer than half a second. */
const LISTEN = 1.5;
/** The three microphones of a MacBook, one by one. */
const MICROPHONES = 3;
/** The samples a second at which every app hears them later. */
const RATE = 48_000;
/** The last press is still in the air when a new take could begin. */
const SETTLE = 450;
/** So often a sentence is asked for again. Then it stays as it is, and the file says so. */
const PATIENCE = 2;
/** The phone stands right once it did for so many milliseconds. After the longer time the person may go on in any case. */
const [STEADY, ENOUGH] = [1_200, 25_000];

const page = document.getElementById("page");
const foot = document.getElementById("foot");
const corner = document.getElementById("corner");

let me = null;
let ear = null;
let running = null; // the take that is spoken now
let beside = null; // the room that the phone makes now, and how loud the two and the whisper were found
let shown = 0;
let awake = null;
let isFaceThere = false;
const face = mirror({ words: say("mirror"), level: () => Math.min(1, (ear?.level() ?? 0) * 2), sees: (is) => { isFaceThere = is; } });

/** Shows one thing. "speaks" has something to say under the mirror, "reads" is a page to read. */
function show(look, { inside, acts = [], small = "", right = null }) {
  shown += 1;
  document.body.className = `window ${look}`;
  page.replaceChildren(...inside.filter(Boolean));
  foot.replaceChildren(...[acts.length ? el("div", { class: "acts" }, acts) : null, el("p", { class: "small", role: "status" }, small)].filter(Boolean));
  corner.replaceChildren(...[right].filter(Boolean));
  scrollTo(0, 0);
  if (look !== "reads" && shown > 1) foot.querySelector(".is-ink")?.focus({ preventScroll: true });
}
const small = (text) => { foot.querySelector(".small").textContent = text; };
/** Writes only what is new: a word that is read aloud by the Mac must not be said again and again. */
const write = (node, text) => { if (node.textContent !== text) node.textContent = text; };

// The space bar and the arrow press what is black, wherever the keyboard is.
addEventListener("keydown", (event) => {
  if (event.repeat || !["Space", "ArrowRight"].includes(event.code) || event.target.closest?.("input, button, .menu")) return;
  event.preventDefault();
  foot.querySelector(".is-ink:not(:disabled)")?.click();
});

// ---------- what there is to do ----------

/** Everything a person says, in order. */
const steps = () => stepsOf(words, LANGUAGE, me.set, me.turn);
const ready = async () => (await keep.takes()).filter(({ state }) => state === "ready").sort((one, two) => one.at - two.at);

// ---------- the pages before ----------

const button = (id, then) => pill(say(id), then, "is-ink");

async function front() {
  const isBegun = (await ready()).length > 0;
  show("", {
    inside: [el("h1", {}, say("front")), el("p", { class: "say" }, say("frontText")), el("p", { class: "how" }, say("frontHow"))],
    acts: [button(isBegun ? "goOn" : "begin", me.signed ? before : paper)],
    right: me.signed ? erase() : null,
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

/** The person sees themselves, and sits down so that the camera sees their mouth. */
async function before() {
  const hint = el("p", { class: "hint", role: "status" });
  show("speaks", { inside: [face.node, el("h1", {}, say("readyTitle")), el("p", { class: "say" }, say("readyText")), hint], acts: [button("ready", next)] });
  const mine = shown;
  if (!await listening()) return;
  foot.querySelector(".is-ink").disabled = false;
  small("");
  while (mine === shown) {
    write(hint, isFaceThere ? "" : say("noFace"));
    await new Promise((go) => setTimeout(go, 300));
  }
}

// ---------- microphones and camera ----------

async function stayAwake(on) {
  if (!on) { awake?.release().catch(() => {}); awake = null; return; }
  try { awake ??= await navigator.wakeLock?.request("screen"); } catch { awake = null; }
  awake?.addEventListener("release", () => { awake = null; }, { once: true });
}
document.addEventListener("visibilitychange", () => { if (!document.hidden && ear) stayAwake(true); });

function closeEar() {
  ear?.close();
  ear = null;
  face.live(false);
  stayAwake(false);
}

const TROUBLES = { NotAllowedError: "blocked", NotFoundError: "noMicrophone", CameraNotAllowedError: "cameraBlocked", CameraNotFoundError: "noCamera", OneMicrophone: "oneMicrophone", OtherRate: "otherRate" };

/** Opens the MacBook's own microphones and its camera. Says false when a page about that is shown instead. */
async function listening() {
  if (ear) return true;
  const asked = shown;
  small(say("opening"));
  foot.querySelector(".is-ink").disabled = true;
  try {
    const next = await open({ lost: paused, isSeen: true });
    const { channels, rate } = next.shape;
    const trouble = channels !== MICROPHONES ? "OneMicrophone" : rate !== RATE ? "OtherRate" : null;
    if (asked !== shown || trouble) next.close();
    if (asked !== shown) return false;
    if (trouble) throw Object.assign(new Error(`${channels} microphones, ${rate} Hz`), { name: trouble });
    ear = next;
  } catch (error) {
    console.error(error);
    problem(TROUBLES[error.name] ?? "broken");
    return false;
  }
  navigator.storage?.persist?.().catch(() => {});
  stayAwake(true);
  face.live(true);
  return true;
}

function problem(id) {
  leave();
  const more = `${id}Text`;
  show("", { inside: [el("h1", {}, say(id)), more in words ? el("p", { class: "say" }, say(more)) : null], acts: [button("tryAgain", before)], right: pill(say("stop"), front, "is-quiet") });
}

/** The microphones went away by themselves, or the person stopped: the sentence is read again. */
function paused() {
  leave();
  show("", { inside: [el("h1", {}, say("paused")), el("p", { class: "say" }, say("pausedText"))], acts: [button("resume", before)], right: erase() });
}

function leave() {
  const take = running;
  running = null;
  face.records(false);
  closeEar();
  // The phone may have been turned, or taken away.
  beside = null;
  if (take) discard(take);
}

async function discard(take) {
  await take.leave();
  await keep.drop(take.record.id).catch(() => {});
}

// ---------- the two from the phone ----------

/** The talkers go to the phone, and the phone goes two steps away. */
function talkers(step) {
  const play = pill(say("talkersPlay"), () => loudness(step));
  const send = pill(say("talkersSend"), async () => {
    const sound = await (await answer(`../sounds/${TALKERS}`)).blob();
    const how = await give(new File([sound], ON_PHONE, { type: "audio/mpeg" }), say("save")).catch(() => { small(say("unsent")); });
    if (!how) return;
    send.classList.remove("is-ink");
    play.classList.add("is-ink");
    play.focus({ preventScroll: true });
  }, "is-ink");
  show("speaks", {
    inside: [face.node, el("h1", {}, say("talkersTitle")), el("p", { class: "say" }, say("talkersText"))],
    acts: [send, play], right: pill(say("stop"), paused, "is-quiet"),
  });
}

/** The person turns the phone until the talkers are as loud beside their whisper as this room wants it. */
async function loudness(step, isGone = false) {
  const { room } = step;
  const whisper = middle((await ready()).filter(({ kind, room }) => room === "quiet" && kind !== "aloud").map(({ loudness }) => loudness.voice));
  const [dot, hint] = [el("i"), el("p", { class: "hint", role: "status" })];
  const track = el("div", { class: "track", "aria-hidden": "true" }, dot);
  let found = null;
  const on = button("goOn", () => { beside = { room, whisper, talkers: found }; reading(step, 0); });
  on.disabled = true;
  show("speaks", {
    inside: [face.node, el("h1", {}, say(`${room}Title`)), el("p", { class: "say" }, say(isGone ? "gone" : "levelText")), track, hint],
    acts: [on], right: pill(say("stop"), paused, "is-quiet"),
  });
  const mine = shown;
  const began = performance.now();
  let since = Infinity;
  ear?.forget();
  while (mine === shown && ear) {
    const levels = ear.recent(3);
    if (levels.length * FRAME >= 1) {
      found = measure(levels).voice;
      const { dot, turn } = placeOf(found, whisper, room);
      track.style.setProperty("--dot", dot.toFixed(3));
      track.classList.toggle("is-right", !turn);
      write(hint, say(turn ?? "right"));
      const now = performance.now();
      since = turn ? Infinity : Math.min(since, now);
      const isEnough = now - since > STEADY || now - began > ENOUGH;
      if (isEnough === on.disabled) {
        on.disabled = !isEnough;
        if (isEnough) on.focus({ preventScroll: true });
      }
    }
    await new Promise((go) => setTimeout(go, 200));
  }
}

/** How loud the two are now, while nobody else says anything. */
async function twoAlone() {
  while (ear && ear.recent(LISTEN).length < Math.round(LISTEN / FRAME)) await new Promise((go) => setTimeout(go, 50));
  if (!ear) throw new Error("the microphones are closed");
  return measure(ear.recent(LISTEN)).voice;
}

// ---------- whispering ----------

async function begin(step, asked) {
  await film();
  // The person stopped meanwhile.
  if (!ear) return null;
  const record = {
    id: crypto.randomUUID(), state: "open", version: 1, app: "mac", round: ROUND, set: me.set, turn: me.turn, language: LANGUAGE,
    time: new Date().toISOString(), device: "mac", ...ear.shape, ...step, noise: { kind: step.room === "quiet" ? "none" : "talkers" }, asked,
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
  face.records(false);
  ear?.forget();
  const { about, body } = await cut();
  const { record } = take;
  const round = (value) => Math.round(value * 100) / 100;
  const heard = listenFor(keep.firstOf(await keep.pieces(record.id), record), record.rate);
  // Nobody whispers 32 letters a second. This is about time, never about words.
  let trouble = take.seconds < (isSample(record) ? SAMPLE : record.text.length / 32) ? "early" : null;
  // Beside the talkers it is their voice that has a pitch.
  if (!trouble && record.room === "quiet") trouble = wrong(heard);
  if (trouble === "voice" && record.kind === "aloud") trouble = null;
  if (!trouble && about.faces < 0.5) trouble = "unseen";
  if (trouble && record.asked < PATIENCE) { await keep.drop(record.id); return trouble; }
  if (record.room !== "quiet") {
    // Every sentence is measured by itself. A phone that locked, rang or reached the end is noticed here.
    const talkers = await twoAlone();
    if (beside.talkers - talkers > GONE) { await keep.drop(record.id); return "gone"; }
    Object.assign(record.noise, { room: beside.room, talkers: round(talkers), under: round(beside.whisper - talkers) });
  }
  const { voice, room, spoken } = measure(take.levels);
  await keep.saveFilm(record.id, body);
  await keep.saveTake({
    ...record, state: "ready", seconds: round(take.seconds), pitched: heard.pitched === null ? null : round(heard.pitched), above: round(heard.above),
    loudness: { voice: round(voice), room: round(room), spoken: round(spoken), clipped: Math.round(take.peaks * 1e6) / 1e6 },
    film: { ...about, began: Math.round((about.began - take.from) * 1e4) / 1e4 }, ...(trouble ? { trouble } : {}),
  });
  return null;
}

/** The first page that isn't done yet, or the end. */
async function next() {
  const had = new Set((await ready()).map(({ at }) => at));
  const step = steps().find(({ at }) => !had.has(at));
  if (!step) { leave(); return sending(); }
  if (!await listening()) return;
  if (step.room === "quiet" || step.room === beside?.room) return reading(step, 0);
  // Once the phone talks it only has to be turned up.
  if (beside) loudness(step);
  else talkers(step);
}

function reading(step, asked, trouble = null) {
  const isSilent = step.kind === "silent";
  const done = button("next", finished);
  done.disabled = true;
  const how = say(`${step.kind === "whisper" ? step.room : step.kind}How`);
  const count = isSilent ? el("p", { class: "count" }, String(SILENCE)) : null;
  const hint = el("p", { class: "hint", role: "status" }, trouble ? say(trouble) : "");
  show("speaks", {
    inside: [face.node, el("p", { class: "how" }, how), count ?? el("p", { class: isSample(step) ? "words is-long" : "words" }, step.text), hint],
    acts: isSilent ? [] : [done], small: say("step", { n: step.at + 1, of: steps().length }), right: pill(say("stop"), paused, "is-quiet"),
  });
  const mine = shown;
  setTimeout(async () => {
    if (mine !== shown || !ear) return;
    try {
      const take = await begin(step, asked);
      if (mine !== shown || !take) return void (take && discard(take));
      running = take;
    } catch (error) { return failed(error); }
    face.records(true);
    done.disabled = false;
    done.focus({ preventScroll: true });
    follow();
  }, SETTLE);

  async function follow() {
    while (mine === shown && running) {
      const left = Math.ceil((isSilent ? SILENCE : LONGEST) - running.seconds);
      if (left <= 0) return isSilent ? finished() : paused();
      if (isSilent) write(count, String(left));
      await new Promise((go) => setTimeout(go, 100));
    }
  }
  function failed(error) {
    console.error(error);
    if (mine === shown) problem(error?.name === "QuotaExceededError" ? "full" : "broken");
  }
  async function finished() {
    const take = running;
    if (!take) return;
    running = null;
    done.disabled = true;
    if (step.room !== "quiet") write(hint, say("between"));
    let wrongWith;
    try {
      wrongWith = await finish(take);
    } catch (error) {
      await keep.drop(take.record.id).catch(() => {});
      return failed(error);
    }
    if (mine !== shown) return;
    if (wrongWith === "gone") loudness(step, true);
    else if (wrongWith) reading(step, asked + 1, wrongWith);
    // This take is good, and stays, whatever happens to what comes after it.
    else next().catch(failed);
  }
}

// ---------- sending ----------

async function sending() {
  const takes = await ready();
  me.files = (me.files ?? 0) + 1;
  await keep.savePerson(me);
  const parcel = await pack({ person: me.id, number: me.files, signed: me.signed, isTry: place.try, takes, before: [], soundOf: keep.pieces, filmOf: keep.film, round: ROUND });
  const send = button("send", async () => {
    const how = await give(parcel, say("save")).catch(() => { small(say("unsent")); });
    if (!how) return;
    me.sent = new Date().toISOString();
    await keep.savePerson(me);
    if (how === "save") thanks("saved", say("savedText", { file: parcel.name }));
    else thanks("thanks", say("sharedText"));
  });
  show("", {
    inside: [el("h1", {}, say("doneTitle")), el("p", { class: "say" }, say("doneText"))],
    acts: [send], small: say("size", { n: Math.max(1, Math.round(parcel.size / 1e6)) }), right: erase(),
  });
}

function thanks(title, text) {
  show("", { inside: [el("h1", {}, say(title)), text ? el("p", { class: "say" }, text) : null], acts: [pill(say("again"), sending)], right: erase() });
}

const erase = () => {
  const word = pill(say("delete"), () => question(word, { title: say("deleteSure"), text: say("deleteText"), yes: say("deleteYes"), no: say("deleteNo") }, async () => {
    // Who has a file has sent it, or may have: the note goes to everybody.
    const note = farewell(me.id, ROUND);
    await keep.forget();
    await forgetFiles();
    me = fresh();
    await keep.savePerson(me);
    show("", {
      inside: [el("h1", {}, say("noteTitle")), el("p", { class: "say" }, say("noteText"))],
      acts: [pill(say("done"), front), button("noteSend", () => give(note, say("save")).catch(() => small(say("unsent"))))],
    });
  }), "is-quiet");
  return word;
};

// ---------- the beginning ----------

const chance = (count) => Math.floor(Math.random() * count);
/** Which ten sentences, and with which of them the person begins. */
const fresh = () => {
  const sets = Object.keys(words.sets);
  const set = sets[chance(sets.length)];
  return { id: crypto.randomUUID(), set, turn: chance(words.sets[set].length) };
};

async function start() {
  if (!isMacApp) return show("", { inside: [el("h1", {}, say("needsApp")), el("p", { class: "say" }, say("needsAppText"))] });
  keep.named("ramble-whispers");
  me = (await keep.person()) ?? fresh();
  await keep.savePerson(me);
  // A take that a page left open when it died is whispered again.
  for (const take of await keep.takes()) if (take.state === "open") await keep.drop(take.id);
  if (me.sent) thanks("thanks");
  else front();
}

start().catch((error) => {
  console.error(error);
  show("", { inside: [el("h1", {}, say("broken"))], acts: [button("tryAgain", () => location.reload())] });
});
