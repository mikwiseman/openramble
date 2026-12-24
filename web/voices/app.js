// The app: sign, read in quiet, music on, read on, talk. One page that shows
// one thing at a time.

import { change, el, fill, pill, question } from "./dom.js";
import * as keep from "./keep.js";
import { grow, growDays } from "./look/field.js";
import { isGone, judge, mean, measure, percentile, trouble } from "./loud.js";
import { open } from "./microphone.js";
import { farewell, fitting, give, pack, way } from "./parcel.js";
import { round, topic } from "./plan.js";
import { isMacApp } from "./shell.js";
import { HIGH, signature, WIDE } from "./signature.js";
import { KINDS, player } from "./sounds.js";

const json = async (path) => (await fetch(new URL(path, import.meta.url))).json();
const [allWords, consent, place, ...speech] = await Promise.all(
  ["texts/words.json", "texts/consent.json", "place.json", "texts/sentences-ru.json", "texts/topics-ru.json", "texts/sentences-en.json", "texts/topics-en.json"].map(json),
);
const texts = { ru: { sentences: speech[0], topics: speech[1] }, en: { sentences: speech[2], topics: speech[3] } };

/** A talk is cut here into another take, and nobody notices. */
const LONG_TALK = 300;
/** After so many seconds a talk is plenty. */
const PLENTY = 60;
/** So many days a recording that was sent stays here, in case the file gets lost. */
const SPARE = 30;
/** The part of its own loudness that a computer begins to play music with. */
const FIRST_VOLUME = 0.25;

const agent = navigator.userAgent;
const isPad = /Macintosh/.test(agent) && navigator.maxTouchPoints > 1;
const device = /iPhone/.test(agent) ? "iphone" : isPad || /iPad/.test(agent) ? "ipad" : /Android/.test(agent) ? "android" : /Macintosh/.test(agent) ? "mac" : /Windows/.test(agent) ? "windows" : "linux";
/** What is held in the hand can't play music and hear it: see README.md. */
const isHeld = ["iphone", "ipad", "android"].includes(device);

const page = document.getElementById("page");
const foot = document.getElementById("foot");
const corner = document.getElementById("corner");
const field = grow(document.getElementById("field"), { size: "stage", seed: 11 });
const meadow = grow(document.getElementById("meadow"), { size: "stage", seed: 11, hears: false });

let me = null;
let language = "en"; // of the page
let ear = null;
let music = null;
let days = null;
let awake = null;

// ---------- words ----------

const say = (id, values = {}) => (allWords[language][id] ?? id).replace(/\{(\w+)\}/g, (whole, name) => values[name] ?? whole);
const count = (id, n) => {
  const form = new Intl.PluralRules(language).select(n);
  return say(`${id}#${form}` in allWords[language] ? `${id}#${form}` : `${id}#other`, { n: new Intl.NumberFormat(language).format(n) });
};

function speak(next) {
  language = next;
  document.documentElement.lang = next;
  document.title = say("title");
}

// ---------- the page ----------

let shown = 0;
/**
 * Shows one thing. `look` is a class of the body: "grows" has reeds at the foot,
 * "counts" the field of what was given, "reads" is a page to read.
 */
function show(look, { inside, acts = [], small = "", right = null }) {
  shown += 1;
  document.body.className = `window ${look}${ear ? " hears" : ""}`;
  meadow.phase(look === "grows" && !ear ? "listening" : "resting");
  page.replaceChildren(...inside.filter(Boolean));
  foot.replaceChildren(...[acts.length ? el("div", { class: "acts" }, acts) : null, el("p", { class: "small", role: "status" }, small)].filter(Boolean));
  corner.replaceChildren(...[right].flat().filter(Boolean));
  if (look !== "counts") { days?.clear(); days = null; }
  scrollTo(0, 0);
  const main = foot.querySelector(".is-ink");
  if (main && look !== "reads" && shown > 1) main.focus({ preventScroll: true });
}
const small = (words) => { const line = foot.querySelector(".small"); if (line && line.textContent !== words) line.textContent = words; };

// The space bar and the arrow press what is black, wherever the keyboard is.
addEventListener("keydown", (event) => {
  if (event.repeat || !["Space", "ArrowRight"].includes(event.code) || event.target.closest?.("input, button, .menu")) return;
  event.preventDefault();
  foot.querySelector(".is-ink:not(:disabled)")?.click();
});

const tabs = (again) => el("div", { class: "tabs" }, [["ru", "Русский"], ["en", "English"]].map(([one, words]) =>
  el("button", { type: "button", class: "tab", lang: one, "aria-pressed": String(one === language), onclick: () => { speak(one); again(); } }, words)));

/** While a person reads or talks the screen stays on. */
async function stayAwake(on) {
  if (!on) { awake?.release().catch(() => {}); awake = null; return; }
  try { awake ??= await navigator.wakeLock?.request("screen"); } catch { awake = null; }
  awake?.addEventListener("release", () => { awake = null; }, { once: true });
}

// ---------- signing ----------

/** Whoever has Russian on their device most likely speaks both. */
const spoken = () => (language === "ru" || navigator.languages.some((one) => /^ru\b/i.test(one)) ? ["ru", "en"] : ["en"]);

const blanks = () => ({ ...consent[language].blank, ...Object.fromEntries(Object.entries(place[language] ?? {}).filter(([, value]) => value)) });
/** The text of a document with the names in it, and what is still missing marked. */
function paper(document_) {
  const values = blanks();
  const written = (text) => text.split(/(\{\w+\})/).filter(Boolean).map((part) => {
    const name = /^\{(\w+)\}$/.exec(part)?.[1];
    if (!name) return part;
    return values[name] === consent[language].blank[name] ? el("span", { class: "is-blank" }, values[name]) : values[name];
  });
  return el("article", { class: "paper" }, el("h2", {}, document_.title), document_.parts.map(([head, text]) => el("section", {}, el("h3", {}, head), el("p", {}, written(text)))));
}
const plain = (document_) => document_.parts.map(([head, text]) => `${head}. ${text.replace(/\{(\w+)\}/g, (_, name) => blanks()[name])}`).join("\n\n");

const SVG = "http://www.w3.org/2000/svg";
function lines(path, name) {
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("viewBox", `0 0 ${WIDE} ${HIGH}`);
  svg.setAttribute("class", name);
  const drawn = document.createElementNS(SVG, "path");
  drawn.setAttribute("d", path);
  svg.append(drawn);
  return svg;
}
const dated = (time) => new Intl.DateTimeFormat(language, { dateStyle: "long" }).format(new Date(time));

function hello() {
  show("grows", {
    inside: [el("h1", {}, say("hello")), el("p", { class: "say" }, say("helloText"))],
    acts: [pill(say("begin"), () => signing(), "is-ink")],
    small: place.try ? say("try") : "",
    right: tabs(hello),
  });
}

function signing(done = [], name = "") {
  const document_ = consent[language].documents[done.length];
  const input = el("input", { class: "well", name: "name", autocomplete: "name", placeholder: say("name"), "aria-label": say("name"), value: name, maxlength: 120 });
  const svg = lines("", "");
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-label", say("signHere"));
  const hint = el("p", { class: "hint", role: "status" });
  const here = el("span", {}, say("signHere"));
  const wipe = pill(say("signAgain"), () => mine.clear(), "is-quiet");
  wipe.hidden = true;
  const mine = signature(svg, () => { here.hidden = wipe.hidden = false; here.hidden = Boolean(mine.text()); wipe.hidden = !mine.text(); });
  svg.addEventListener("pointerdown", () => { here.hidden = true; });

  async function sign() {
    const written = input.value.trim().replace(/\s+/g, " ");
    if (written.length < 3) { hint.textContent = say("nameMissing"); return input.focus(); }
    if (!mine.isThere()) { hint.textContent = say("signatureMissing"); return; }
    const all = [...done, { id: document_.id, title: document_.title, text: plain(document_), signature: mine.text(), time: new Date().toISOString() }];
    if (all.length < consent[language].documents.length) return signing(all, written);
    me = { ...me, languages: me.languages ?? spoken(), signed: { version: consent.version, language, name: written, documents: all } };
    await keep.savePerson(me);
    navigator.storage?.persist?.().catch(() => {});
    home();
  }

  show("reads", {
    inside: [
      el("p", { class: "say" }, say(done.length ? "secondDocument" : "firstDocument")),
      paper(document_), el("hr"),
      el("form", { class: "signs", onsubmit: (event) => { event.preventDefault(); sign(); } }, input, el("div", { class: "sign-here" }, svg, here, wipe), hint, el("button", { class: "pill is-ink" }, say("sign"))),
    ],
    right: done.length ? null : tabs(() => signing(done, input.value)),
  });
}

function copy() {
  const { name, documents } = me.signed;
  const inside = el("body", {}, documents.map((one) => el("article", {}, el("h1", {}, one.title), one.text.split("\n\n").map((text) => el("p", {}, text)), lines(one.signature, ""), el("p", {}, say("signedOn", { name, date: dated(one.time) })))));
  const style = "body{font:16px/1.5 system-ui,sans-serif;max-width:42em;margin:3em auto;padding:0 1.5em}svg{width:240px}path{fill:none;stroke:#000;stroke-width:3.5;stroke-linecap:round;stroke-linejoin:round}article+article{margin-top:4em;break-before:page}";
  return `<!doctype html><html lang="${me.signed.language}"><meta charset="utf-8"><title>Ramble</title><style>${style}</style>${inside.outerHTML}</html>`;
}
async function keepCopy() {
  await give(new File([copy()], "ramble-consent.html", { type: "text/html" }), say("saveFile"));
}

function signedPage() {
  const { name, documents } = me.signed;
  const erase = pill(say("deleteAll"), () => question(erase, { title: say("deleteSure"), text: say("deleteText"), yes: say("deleteYes"), no: say("deleteNo") }, eraseAll), "is-danger");
  show("reads", {
    inside: [
      ...documents.flatMap((one) => [el("article", { class: "paper" }, el("h2", {}, one.title), one.text.split("\n\n").map((text) => el("p", {}, text)), lines(one.signature, "signature"), el("p", { class: "how" }, say("signedOn", { name, date: dated(one.time) }))), el("hr")]),
      el("div", { class: "row" }, pill(say("keepCopy"), keepCopy), erase),
    ],
    right: pill(say("back"), home, "is-quiet"),
  });
}

/** Deletes everything here. What was sent is deleted by a note that the person sends after it. */
async function eraseAll() {
  const wasSent = (await given()).some((take) => take.state !== "ready");
  await keep.forget();
  me = wasSent ? { leaves: me.id } : {};
  if (wasSent) await keep.savePerson(me);
  goodbye();
}

function goodbye() {
  const ended = () => show("", { inside: [el("h1", {}, say("deleted")), el("p", { class: "say" }, say("deletedText"))] });
  if (!me.leaves) return ended();
  const note = farewell(me.leaves);
  const isShared = way(note) === "share";
  show("", {
    inside: [el("h1", {}, say("noteTitle")), el("p", { class: "say" }, say(isShared ? "noteShare" : "noteSave", { file: note.name }))],
    acts: [pill(say(isShared ? "noteSend" : "saveFile"), async () => {
      if (!(await give(note, say("saveFile")).catch(troubled))) return;
      await keep.forget();
      me = {};
      ended();
    }, "is-ink")],
  });
}

// ---------- home ----------

/** All takes that count, the newest last. */
const given = async () => (await keep.takes()).filter((take) => take.state !== "open").sort((one, two) => (one.time < two.time ? -1 : 1));

async function home() {
  closeEar();
  silence();
  await Promise.all(saving);
  const all = await given();
  const seconds = all.reduce((sum, take) => sum + take.seconds, 0);
  const minutes = Math.floor(seconds / 60);
  const waiting = all.filter((take) => take.state === "ready");
  const languages = me.languages.length > 1 ? "both" : me.languages[0];
  const word = change(languages, [["both", say("languageBoth")], ["ru", say("languageRu")], ["en", say("languageEn")]], async (next) => {
    me.languages = next === "both" ? ["ru", "en"] : [next];
    await keep.savePerson(me);
    home();
  });
  show("counts", {
    inside: [
      el("h1", {}, minutes ? count("homeMinutes", minutes) : say(seconds ? "homeSoon" : "homeFirst")),
      el("p", { class: "say" }, fill(say("language"), { word })),
      seconds ? null : el("p", { class: "say" }, say("homeRead")),
    ],
    acts: [pill(say("read"), startRound, waiting.length ? "" : "is-ink"), pill(say("talk"), startTalk), waiting.length ? pill(say("send"), () => sending(waiting), "is-ink") : null],
    small: waiting.length ? say("onlyHere") : "",
    right: pill(say("signed"), signedPage, "is-quiet"),
  });
  const spare = all.filter((take) => take.state === "sent");
  if (!waiting.length && spare.length) foot.querySelector(".small").append(`${say("allSent")} `, el("button", { type: "button", class: "change", onclick: () => sending(spare) }, say("sendAgain")));
  if (all.length) days = growDays(document.getElementById("given"), all.slice(-90).map((take) => Math.round(take.seconds * 10)));
}

// ---------- sending ----------

/** A file could not be given away: it is still here, so another press may do. */
const troubled = () => small(say("broken"));

/** Makes a file of `takes` and gives it away. What doesn't fit goes into the next one. */
async function sending(takes) {
  const part = fitting(takes);
  const minutes = Math.floor(part.reduce((sum, take) => sum + take.seconds, 0) / 60);
  const go = pill(say("send"), async () => {
    const how = await give(parcel, say("saveFile")).catch(troubled);
    if (!how) return;
    const sent = new Date().toISOString();
    for (const take of part) await keep.saveTake({ ...take, state: "sent", sent });
    const rest = takes.slice(part.length);
    show("grows", {
      inside: [el("h1", {}, say(how === "share" ? "thanks" : "savedTitle")), how === "save" ? el("p", { class: "say" }, say("savedText", { file: parcel.name })) : null, el("p", { class: "say" }, say("spare", { n: SPARE }))],
      acts: [rest.length ? pill(say("nextFile"), () => sending(rest), "is-ink") : pill(say("done"), home, "is-ink")],
    });
  }, "is-ink");
  go.disabled = true;
  show("grows", {
    inside: [el("h1", {}, minutes ? count("oneFile", minutes) : say("oneFileSoon")), el("p", { class: "say" })],
    acts: [go],
    right: pill(say("later"), home, "is-quiet"),
  });
  const asked = shown;
  me.files = (me.files ?? 0) + 1;
  await keep.savePerson(me);
  const before = (await given()).filter((take) => take.state !== "ready").map((take) => take.id);
  const parcel = await pack({ person: me.id, number: me.files, signed: me.signed, isTry: place.try, takes: part, before, soundOf: keep.pieces });
  if (asked !== shown) return;
  // The sheet opens only right after a press, so the file is ready before it.
  const isShared = way(parcel) === "share";
  if (!isShared) go.textContent = say("saveFile");
  page.querySelector(".say").textContent = say(isShared ? "sendShare" : "sendSave");
  small(say("size", { n: new Intl.NumberFormat(language).format(Math.max(1, Math.round(parcel.size / 1e6))) }));
  go.disabled = false;
  go.focus({ preventScroll: true });
}

// ---------- a round ----------

let now = null; // the round that runs: its steps, where it is, how loud the person and the room were

document.addEventListener("visibilitychange", () => { if (!document.hidden && ear) stayAwake(true); });

async function used() {
  const times = {};
  const all = await given();
  for (const { name, part } of all) if (!part) times[name] = (times[name] ?? 0) + 1;
  return { times, talks: all.filter((take) => take.kind === "talk" && !take.part).length };
}

async function startRound() {
  const { times, talks } = await used();
  now = { steps: round({ texts, languages: me.languages, used: times, talks }), at: 0, voices: [], rooms: [], seconds: 0 };
  step();
}
async function startTalk() {
  const { times, talks } = await used();
  now = { steps: [{ kind: "talk", loud: false, ...topic(texts, me.languages, times, talks) }], at: 0, voices: [], rooms: [], seconds: 0 };
  step();
}

function closeEar() {
  ear?.close();
  ear = null;
  field.phase("resting");
  document.body.classList.remove("hears");
  now?.stopWatching?.();
  stayAwake(false);
}
function silence() {
  music?.stop();
  music = null;
}

/** Opens the microphone if it is closed. Says false when a page about that is shown instead. */
async function listening() {
  if (ear) return true;
  const asked = shown;
  small(say("opening"));
  try {
    const next = await open({ lost: paused });
    if (asked !== shown) { next.close(); return false; }
    ear = next;
  } catch (error) {
    const words = { NotAllowedError: isMacApp ? "blockedMac" : "blocked", SecurityError: "blocked", NotFoundError: "noMicrophone" }[error.name] ?? "broken";
    problem(say(words), step);
    return false;
  }
  stayAwake(true);
  document.body.classList.add("hears");
  meadow.phase("resting");
  field.phase("listening");
  const watch = () => { if (!ear) return; field.level(ear.level()); requestAnimationFrame(watch); };
  watch();
  return true;
}

function problem(words, again) {
  closeEar();
  show("grows", { inside: [el("h1", {}, words)], acts: [pill(say("tryAgain"), again, "is-ink")], right: pill(say("stop"), home, "is-quiet") });
}

/** The microphone went away by itself, or the page was left. */
async function paused() {
  const { take, record } = now ?? {};
  closeEar();
  music?.pause();
  show("grows", {
    inside: [el("h1", {}, say("paused")), el("p", { class: "say" }, say("pausedText"))],
    acts: [pill(say("resume"), () => { music?.play().catch(() => {}); step(); }, "is-ink")],
    right: pill(say("stop"), home, "is-quiet"),
  });
  now.take = null;
  // A sentence is read again as a whole. A talk goes on where it was.
  if (!take) return;
  if (record.kind === "read" || take.seconds < 1) return discard(take, record);
  if (await finish(take, { ...record, cut: true }, 0)) now.steps[now.at].part = (record.part ?? 0) + 1;
}

const step = () => {
  const one = now.steps[now.at];
  if (!one) return thanks();
  return { read: reading, music: musicOn, talk: talking }[one.kind](one);
};
const onward = () => { now.at += 1; step(); };

/** Begins a take of what is on the page. */
function begin(one) {
  const record = {
    id: crypto.randomUUID(), state: "open", version: 1, app: isMacApp ? "mac" : "web", consent: me.signed.version,
    time: new Date().toISOString(), device, ...ear.shape, kind: one.kind, language: one.language, name: one.name, text: one.text,
    ...(one.part ? { part: one.part } : {}),
    noise: one.loud && now.noise ? { ...now.noise, ...(music ? music.place() : {}) } : { kind: "none" },
  };
  const written = keep.saveTake(record);
  const take = ear.begin(async (piece, turn) => {
    await written;
    // A full disk is said at once, not at the end of a long talk.
    await keep.savePiece(record.id, turn, piece).catch((error) => { unkept(record, error); throw error; });
  });
  take.written.push(written);
  written.catch((error) => unkept(record, error));
  Object.assign(now, { take, record });
}

async function discard(take, record) {
  await take.leave();
  await keep.drop(record.id).catch(() => {});
}

const saving = new Set();
/** Ends a take and keeps it. Says false when this device could not. */
function finish(take, record, after) {
  const saved = (async () => {
    try {
      await take.end(after);
      const { voice, room, spoken } = measure(take.levels);
      const whole = (value) => Math.round(value * 10) / 10;
      await keep.saveTake({ ...record, state: "ready", seconds: whole(take.seconds), loudness: { voice: whole(voice), room: whole(room), spoken: whole(spoken), clipped: Math.round(take.peaks * 1e6) / 1e6 } });
      now.seconds += take.seconds;
      return true;
    } catch (error) {
      unkept(record, error);
      return false;
    }
  })();
  saving.add(saved);
  saved.finally(() => saving.delete(saved));
  return saved;
}

/** This device could not write a take down. What it had of a talk until then is kept. */
async function unkept(record, error) {
  if (now.unkept === record.id) return;
  now.unkept = record.id;
  // A sentence may still be on its way to the disk while the next one is read.
  const next = now.take && now.record.id !== record.id ? now.record : null;
  now.take = null;
  problem(say(error?.name === "QuotaExceededError" ? "full" : "broken"), step);
  for (const one of [record, next].filter(Boolean)) await rescue(one).catch(() => {});
  // What was sent is only kept to be on the safe side, so it makes room.
  if (error?.name === "QuotaExceededError") await makeRoom(0);
}

/** Keeps what is on the disk of a talk that broke off. A sentence is read again as a whole. */
async function rescue(record) {
  const seconds = (await keep.pieces(record.id)).reduce((sum, piece) => sum + piece.byteLength, 0) / (record.rate * (record.channels ?? 1) * (record.bits ?? 16) / 8);
  if (record.kind === "talk" && seconds >= 2) await keep.saveTake({ ...record, state: "ready", cut: true, seconds: Math.round(seconds * 10) / 10 });
  else await keep.drop(record.id);
}

/** Lets go of the sound of what was sent more than `days` ago. */
async function makeRoom(days) {
  const day = 86_400_000;
  for (const take of await keep.takes()) if (take.state === "sent" && Date.now() - Date.parse(take.sent) > days * day) await keep.letGo(take);
}

async function reading(one, hint = "") {
  const rest = now.steps.slice(now.at + 1).findIndex((next) => next.kind !== "read" || next.loud !== one.loud);
  const isFirst = !ear;
  show("grows", {
    inside: [
      el("p", { class: "how" }, say(one.loud ? "readLoud" : "readQuiet")),
      el("p", { class: "words", lang: one.language, id: "words", "aria-live": "polite" }, one.text),
      el("p", { class: "hint", role: "status" }, hint),
    ],
    acts: [pill(say("again"), () => { discard(now.take, now.record); reading(one); }), pill(say("next"), next, "is-ink")],
    small: rest > 0 ? count("left", rest) : "",
    right: pill(say("stop"), leave, "is-quiet"),
  });
  const [again, main] = foot.querySelectorAll("button");
  if (isFirst) { again.disabled = main.disabled = true; }
  if (!(await listening())) return;
  if (isFirst) { again.disabled = main.disabled = false; small(rest > 0 ? count("left", rest) : ""); main.focus({ preventScroll: true }); }
  begin(one);

  function next() {
    const { take, record } = now;
    const { voice, room } = measure(take.levels);
    if (!one.loud) {
      const wrong = trouble({ levels: take.levels, peaks: take.peaks, text: one.text });
      // Once is enough: a person who says it was right is right.
      if (wrong && now.doubted !== one.name) {
        now.doubted = one.name;
        discard(take, record);
        return reading(one, say({ silent: "silent", little: "heardLittle", close: "tooClose" }[wrong]));
      }
      now.voices.push(voice);
      now.rooms.push(room);
    } else if (now.noise && isGone({ before: now.noise.level, room }) && now.doubted !== one.name) {
      now.doubted = one.name;
      discard(take, record);
      return musicOn(one, say("musicGone"));
    }
    finish(take, record);
    onward();
  }
}

/** Ends a round before its end. What was read is kept, the sentence on the page is not. */
async function leave() {
  const { take, record } = now;
  now.take = null;
  if (take) {
    if (record.kind === "talk" && take.seconds >= 2) await finish(take, record, 0);
    else await discard(take, record);
  }
  if (now.seconds >= 60) thanks();
  else home();
}

// ---------- music ----------

async function musicOn(one, hint = "") {
  const sound = me.sound ?? "song";
  const from = isHeld ? "other" : me.from ?? "here";
  const kinds = { song: say("musicSong"), cafe: say("musicCafe"), talk: say("musicTalk") };
  const choose = (name) => async (value) => { me[name] = value; await keep.savePerson(me); silence(); musicOn(one); };
  const words = {
    sound: change(sound, KINDS.map((kind) => [kind, kinds[kind]]), choose("sound")),
    place: isHeld ? null : change(from, [["here", say("musicHere")], ["other", say("musicPhone")]], choose("from")),
    address: el("strong", {}, place.play),
  };
  const line = el("p", { class: "hint", role: "status" }, hint);
  const ready = pill(say("goOn"), done, "is-ink");
  const start = pill(say("musicStart"), play, "is-ink");
  const anyway = pill(say("goAnyway"), done);
  ready.hidden = anyway.hidden = true;
  start.hidden = from !== "here" || Boolean(music);
  show("grows", {
    inside: [
      el("h1", {}, say("music")),
      el("p", { class: "say" }, fill(say(isHeld ? "musicOther" : "musicWhat"), words)),
      isHeld || from === "here" ? null : el("p", { class: "say" }, fill(say("musicPhoneHow"), words)),
      line,
    ],
    acts: [pill(say("skipMusic"), skip), anyway, start, ready],
    right: pill(say("stop"), leave, "is-quiet"),
  });
  now.take = null;
  if (!(await listening())) return;
  small("");

  const voice = percentile(now.voices, 0.5);
  const room = percentile(now.rooms, 0.5);
  const page_ = shown;
  let good = 0;
  let turns = 0;
  let verdict = "none";
  let level = room;

  async function play() {
    music = player(sound, FIRST_VOLUME);
    ear.forget();
    start.hidden = true;
    try { await music.play(); } catch { silence(); start.hidden = false; line.textContent = say("broken"); }
  }
  if (music) music.play().catch(() => {});

  const watch = setInterval(() => {
    if (page_ !== shown || !ear) return clearInterval(watch);
    const heard = ear.recent(1.5);
    if (from === "here" && !music) return;
    if (heard.length < 20) return;
    turns += 1;
    level = mean(heard);
    verdict = judge({ voice, room, now: level });
    // A computer that plays it finds the right loudness by itself.
    if (music && turns % 3 === 0) {
      const volume = music.volume();
      if (["none", "weak"].includes(verdict)) music.volume(volume * 1.35);
      if (verdict === "strong") music.volume(volume / 1.35);
    }
    const finding = music && music.volume() < 1 && music.volume() > 0.02;
    good = verdict === "good" ? good + 1 : 0;
    const isReady = good >= 5;
    ready.hidden = !isReady && ready.hidden;
    if (isReady) anyway.hidden = true;
    else if (turns > 40) anyway.hidden = !ready.hidden;
    line.textContent = say(good >= 5 ? "musicGood" : finding || (verdict === "none" && turns < 12) ? "musicHush" : { none: "musicNone", weak: "musicWeak", strong: "musicStrong", good: "musicHush" }[verdict]);
    if (isReady && document.activeElement !== ready && !document.querySelector(".menu")) ready.focus({ preventScroll: true });
  }, 250);
  now.stopWatching = () => clearInterval(watch);

  function done() {
    clearInterval(watch);
    now.noise = { kind: sound, from: from === "here" ? "this" : "other", level: Math.round(level * 10) / 10, verdict, ...(music ? { volume: Math.round(music.volume() * 100) / 100 } : {}) };
    if (one.kind === "music") onward();
    else step();
  }
  function skip() {
    clearInterval(watch);
    silence();
    now.noise = null;
    // What was meant for music is read in quiet, and says so.
    now.steps = now.steps.map((next, at) => (at > now.at - 1 ? { ...next, loud: false } : next));
    if (one.kind === "music") onward();
    else step();
  }
}

// ---------- talking ----------

async function talking(one) {
  const isLoud = one.loud && now.noise;
  const how = el("p", { class: "how" }, say(isLoud ? "talkLoud" : "talkHow"));
  const start = pill(say("talkStart"), talk, "is-ink");
  const other = pill(say("otherTopic"), async () => {
    const { times, talks } = await used();
    now.passed = { ...now.passed, [one.name]: 1 };
    now.steps[now.at] = { kind: "talk", loud: one.loud, ...topic(texts, me.languages, { ...times, ...Object.fromEntries(Object.keys(now.passed).map((name) => [name, (times[name] ?? 0) + 1])) }, talks) };
    step();
  });
  show("grows", {
    inside: [how, el("p", { class: "words", lang: one.language }, one.text), el("ul", { class: "asks-list", lang: one.language }, one.asks.map((text) => el("li", {}, text)))],
    acts: [other, start],
    right: pill(say("stop"), leave, "is-quiet"),
  });
  now.take = null;

  async function talk() {
    start.disabled = other.disabled = true;
    if (!(await listening())) return;
    begin(one);
    const main = pill(say("done"), finished, "is-ink");
    foot.querySelector(".acts").replaceChildren(main);
    main.focus({ preventScroll: true });
    let before = 0;
    const clock = setInterval(() => {
      if (!ear || !now.take) return clearInterval(clock);
      const seconds = Math.floor(before + now.take.seconds);
      small(`${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`);
      if (seconds >= PLENTY) how.textContent = say("talkEnough");
      if (now.take.seconds >= LONG_TALK) {
        const { take, record } = now;
        before += take.seconds;
        one.part = (one.part ?? 0) + 1;
        begin(one);
        finish(take, record, 0);
      }
    }, 250);
    now.stopWatching = () => clearInterval(clock);

    async function finished() {
      clearInterval(clock);
      const { take, record } = now;
      now.take = null;
      main.disabled = true;
      if (take.seconds < 2) await discard(take, record);
      else if (!(await finish(take, record))) return;
      onward();
    }
  }
}

function thanks() {
  const minutes = Math.floor(now.seconds / 60);
  const isRound = now.steps.length > 1;
  closeEar();
  silence();
  show("grows", {
    inside: [el("h1", {}, say("thanks")), el("p", { class: "say" }, minutes && isRound ? count("thanksText", minutes) : say("thanksSoon"))],
    acts: [pill(say(isRound ? "another" : "otherTopic"), isRound ? startRound : startTalk), pill(say("send"), async () => {
      await Promise.all(saving);
      const waiting = (await given()).filter((take) => take.state === "ready");
      if (waiting.length) sending(waiting);
      else home();
    }, "is-ink")],
    right: pill(say("later"), home, "is-quiet"),
  });
}

// ---------- the other device, which only plays ----------

function playing(kind = "song") {
  silence();
  music = player(kind);
  const button = pill(say("play"), toggle, "is-ink");
  const names = { song: say("playSong"), cafe: say("playCafe"), talk: say("playTalk") };
  async function toggle() {
    if (music.isPlaying()) music.pause();
    else await music.play().catch(() => {});
    stayAwake(music.isPlaying());
    button.textContent = say(music.isPlaying() ? "pause" : "play");
  }
  show("grows", {
    inside: [
      el("h1", {}, say("playTitle")), el("p", { class: "say" }, say("playText")),
      el("div", { class: "tabs" }, KINDS.map((one) => el("button", { type: "button", class: "tab", "aria-pressed": String(one === kind), onclick: () => { const goes = music.isPlaying(); playing(one); if (goes) foot.querySelector(".is-ink").click(); } }, names[one]))),
    ],
    acts: [button], small: say("credits"), right: tabs(() => playing(kind)),
  });
}

// ---------- the beginning ----------

/** Takes that a page left open when it died: a talk is kept, a sentence is read again. */
async function recover() {
  for (const take of (await keep.takes()).filter((one) => one.state === "open")) await rescue(take);
}

async function start() {
  speak(/^ru\b/i.test(navigator.language) ? "ru" : "en");
  if (location.hash.startsWith("#play")) return playing();
  me = (await keep.person()) ?? {};
  if (me.leaves) return goodbye();
  me.id ??= crypto.randomUUID();
  // Another tab may be recording: what it holds is not lost.
  const isAlone = await new Promise((done) => {
    if (!navigator.locks) return done(true);
    navigator.locks.request("ramble-voices", { ifAvailable: true }, (lock) => { done(Boolean(lock)); return lock ? new Promise(() => {}) : undefined; });
  });
  if (isAlone) await recover();
  if (me.signed) speak(me.signed.language);
  await makeRoom(SPARE);
  if (me.signed) home();
  else hello();
}

start().catch((error) => {
  console.error(error);
  show("", { inside: [el("h1", {}, say("broken"))], acts: [pill(say("tryAgain"), () => location.reload(), "is-ink")] });
});
