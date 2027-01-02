// The filmed rounds share the camera check, one paper, whole takes and a file
// to give away. They have different permissions, prompts and stores.

import { el, languageTabs, pill, question } from "./dom.js";
import * as keep from "./keep.js";
import { FRAME, measure, SILENT } from "./loud.js";
import { AFTER, open } from "./microphone.js";
import { farewell, filled, give, pack } from "./parcel.js";
import { cut, film, forgetFiles, isMacApp, now } from "./shell.js";
import { mirror } from "./mirror.js";
import { listenFor, NOTHING, wrong } from "./whisper/pitch.js";
import { GONE, middle, placeOf, stepsOf } from "./whisper/rooms.js";
import * as talk from "./talk/steps.js";

const isTalk = document.documentElement.dataset.round === "talk";
const ROUND = isTalk ? "talk" : "whisper";
let language = isTalk && navigator.language.startsWith("ru") ? "ru" : "en";
const answer = (path) => fetch(new URL(path, import.meta.url));
const [words, place] = await Promise.all([`${ROUND}/words.json`, "place.json"].map(async (path) => (await answer(path)).json()));
const local = (id) => isTalk ? words[id][language] : words[id];
const say = (id, values = {}) => filled(local(id), values);

/** So many seconds the person says nothing, while the talkers go on. */
const SILENCE = 30;
/** So many seconds a sample lasts at least. Ramble judges it in pieces of 3.5 seconds and needs four good ones. */
const SAMPLE = 20;
/** So many seconds a take lasts at most: Ramble's own reader waits two minutes for the end of one. The person is told so many seconds before. */
const [LONGEST, SOON] = [110, 15];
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
/** So many milliseconds without any sound, and the microphones have died. */
const STALLED = 1_500;
/** The film and the sound of a take begin and end within so many seconds of each other, and a second of film has at least so many pictures. */
const [APART, PICTURES] = [0.25, 10];
/** From this part of its samples on a take is broken by its own loudness, as in loud.js. */
const CLIPPED = 0.001;

const page = document.getElementById("page");
const foot = document.getElementById("foot");
const corner = document.getElementById("corner");

let me = null;
let ear = null;
let running = null; // the take that is spoken now
let ending = null; // the take that is looked at and written down
const writing = new Set(); // what still goes to the disk or away from it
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

/** Nobody deletes anything before this has ended. */
function writes(work) {
  writing.add(work);
  work.catch(() => {}).then(() => writing.delete(work));
  return work;
}
/** A button that hands something over rests meanwhile: pressed twice it would ask for the same file twice. */
const hands = (id, work) => {
  const node = pill(say(id), async () => {
    node.disabled = true;
    try { await work(); } finally { node.disabled = false; }
  }, "is-ink");
  return node;
};

// ---------- what there is to do ----------

/** Everything a person says, in order. */
const steps = () => isTalk ? talk.stepsOf(words, language) : stepsOf(words, language, me.set, me.turn);
const ready = async () => (await keep.takes()).filter(({ state }) => state === "ready").sort((one, two) => one.at - two.at);

// ---------- the pages before ----------

const button = (id, then) => pill(say(id), then, "is-ink");

async function front() {
  const isBegun = me.started || (await ready()).length > 0;
  const languages = isTalk && !me.signed && languageTabs(language, (chosen) => {
    language = me.language = chosen;
    keep.savePerson(me).then(front, () => problem("broken"));
  });
  document.documentElement.lang = language;
  face.node.querySelector("canvas").setAttribute("aria-label", say("mirror"));
  show("", {
    inside: [
      el("h1", {}, say(isTalk ? "title" : "front")),
      el("p", { class: "say" }, say(isTalk ? "front" : "frontText")),
      !isTalk && el("p", { class: "how" }, say("frontHow")),
    ],
    acts: [button(isBegun ? "goOn" : "begin", me.signed ? before : paper)],
    right: me.signed ? erase() : languages,
  });
}

const values = () => ({ ...local("blank"), ...Object.fromEntries(Object.entries(place[language] ?? {}).filter(([, value]) => value)) });

/** One required tick. Only Whisper has a second, optional one. */
function paper() {
  const known = values();
  const paper = local("paper");
  const input = el("input", { class: "well", name: "name", autocomplete: "name", placeholder: say("name"), "aria-label": say("name"), maxlength: 120 });
  const agree = el("input", { type: "checkbox" });
  const publish = isTalk ? null : el("input", { type: "checkbox" });
  const hint = el("p", { class: "hint", role: "status" });
  async function sign(event) {
    event.preventDefault();
    const name = input.value.trim().replace(/\s+/g, " ");
    if (name.length < 3) { hint.textContent = say("nameMissing"); return input.focus(); }
    if (!agree.checked) { hint.textContent = say("agreeMissing"); return agree.focus(); }
    // Pressed twice it is signed once: two openings would close each other's microphones.
    if (me.signed) return;
    const parts = [...paper.parts.map((part) => part.join(". ")), say("agree"), ...(publish?.checked ? [say("publish")] : [])];
    const text = filled(parts.join("\n\n"), known);
    me.signed = {
      version: words.version, language, name, ...(publish && { publish: publish.checked }),
      documents: [{ id: isTalk ? "talk" : "comparison", title: paper.title, text, time: new Date().toISOString() }],
    };
    try { await keep.savePerson(me); } catch { delete me.signed; hint.textContent = say("broken"); return; }
    before();
  }
  show("reads", {
    inside: [
      el("p", { class: "say" }, say("paperLead")),
      el("article", { class: "paper" }, el("h2", {}, paper.title), paper.parts.map(([head, text]) => el("section", {}, el("h3", {}, head), el("p", {}, filled(text, known))))),
      el("hr"),
      el("form", { class: "signs", onsubmit: sign }, input, el("label", { class: "tick" }, agree, say("agree")), publish && el("label", { class: "tick" }, publish, say("publish")), hint, el("button", { class: "pill is-ink" }, say("sign"))),
    ],
    right: pill(isTalk ? say("back") : "Back", front, "is-quiet"),
  });
}

/** The person sees themselves, and sits down so that the camera sees their mouth. */
async function before() {
  // Once a talk has begun the mirror never comes back, even after a restart.
  if (me.started) {
    foot.querySelector(".is-ink").disabled = true;
    return next().catch(() => problem("broken"));
  }
  const hint = el("p", { class: "hint", role: "status" });
  const go = button("ready", async () => {
    if (isTalk && !isFaceThere) return;
    go.disabled = true;
    if (isTalk) {
      face.live(false);
      me.started = true;
      try { await keep.savePerson(me); } catch { return problem("broken"); }
    }
    if (mine === shown) next().catch(() => problem("broken"));
  });
  show("speaks", {
    inside: [face.node, el("h1", {}, say("readyTitle")), el("p", { class: "say" }, say("readyText")), hint],
    acts: [go], right: isTalk && pill(say("stop"), paused, "is-quiet"),
  });
  const mine = shown;
  if (!await listening()) return;
  small("");
  while (mine === shown && !me.started) {
    go.disabled = isTalk && !isFaceThere;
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
  isFaceThere = false;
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
    const trouble = isTalk
      ? (channels === 1 ? null : "broken")
      : channels !== MICROPHONES ? "OneMicrophone" : rate !== RATE ? "OtherRate" : null;
    if (asked !== shown || trouble) next.close();
    if (asked !== shown) return false;
    if (trouble) throw Object.assign(new Error(`${channels} microphones, ${rate} Hz`), { name: trouble });
    ear = next;
  } catch (error) {
    if (asked !== shown) return false;
    console.error(error);
    problem(TROUBLES[error.name] ?? "broken");
    return false;
  }
  navigator.storage?.persist?.().catch(() => {});
  stayAwake(true);
  if (!me.started) face.live(true);
  return true;
}

/** `step` is the sentence that got lost by it. */
function problem(id, step) {
  leave();
  const more = step && id === "broken" ? [] : [`${id}Text`].filter((one) => one in words).map((one) => say(one));
  if (step) more.push(say("lost", { n: step.at + 1, of: steps().length }));
  show("", { inside: [el("h1", {}, say(id)), more.length ? el("p", { class: "say" }, more.join(" ")) : null], acts: [button("tryAgain", before)], right: pill(say("stop"), front, "is-quiet") });
}

/** The microphones went away by themselves, the person stopped, or stayed away too long: the sentence is read again. */
function paused(why) {
  leave();
  show("", { inside: [el("h1", {}, say("paused")), el("p", { class: "say" }, say(why === "tooLong" ? why : "pausedText"))], acts: [button("resume", before)], right: erase() });
}

function leave() {
  const take = running;
  running = null;
  // It is let go wherever it is, and nothing more of it is written down.
  if (ending) ending.isLeft = true;
  face.records(false);
  closeEar();
  // The phone may have been turned, or taken away.
  beside = null;
  if (take) writes(discard(take));
}

async function discard(take) {
  await take.leave();
  await keep.drop(take.record.id).catch(() => {});
}

// ---------- the two from the phone ----------

/** The talkers go to the phone, and the phone goes two steps away. */
function talkers(step) {
  const play = pill(say("talkersPlay"), () => loudness(step));
  const send = hands("talkersSend", async () => {
    const sound = await (await answer(`sounds/${TALKERS}`)).blob();
    const how = await give(new File([sound], ON_PHONE, { type: "audio/mpeg" }), say("save")).catch(() => { small(say("unsent")); });
    if (!how) return;
    send.classList.remove("is-ink");
    play.classList.add("is-ink");
    play.focus({ preventScroll: true });
  });
  show("speaks", {
    inside: [face.node, el("h1", {}, say("talkersTitle")), el("p", { class: "say" }, say("talkersText"))],
    acts: [send, play], right: pill(say("stop"), paused, "is-quiet"),
  });
}

/** The person turns the phone until the talkers are as loud beside their whisper as this room wants it. */
async function loudness(step, isGone = false) {
  const { room } = step;
  const alone = (await ready()).filter(({ kind, room }) => room === "quiet" && kind !== "aloud").map(({ loudness }) => loudness);
  const [whisper, quiet] = [middle(alone.map(({ voice }) => voice)), middle(alone.map(({ room }) => room))];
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
      // As long as the phone is silent there is only the room, and it would pass for two who talk very softly.
      const isHeard = found >= quiet + NOTHING;
      const { dot, turn } = isHeard ? placeOf(found, whisper, room) : { dot: 0, turn: "louder" };
      track.style.setProperty("--dot", dot.toFixed(3));
      track.classList.toggle("is-right", !turn);
      write(hint, say(turn ?? "right"));
      const now = performance.now();
      since = turn ? Infinity : Math.min(since, now);
      const isEnough = isHeard && (now - since > STEADY || now - began > ENOUGH);
      if (isEnough === on.disabled) {
        on.disabled = !isEnough;
        if (isEnough) on.focus({ preventScroll: true });
      }
    }
    await new Promise((go) => setTimeout(go, 200));
  }
}

// ---------- whispering ----------

const later = (time) => new Promise((go) => setTimeout(go, time));

/** Waits until `isThere`. What takes longer than `most` milliseconds doesn't come any more. */
async function until(isThere, most) {
  for (const since = performance.now(); !isThere(); await later(10)) if (performance.now() - since > most) throw new Error("the microphones have died");
}

async function begin(step, asked, isMine) {
  await film();
  // The person stopped meanwhile.
  if (!ear || !isMine()) return null;
  const record = {
    id: crypto.randomUUID(), state: "open", version: 1, app: "mac", round: ROUND, language,
    time: new Date().toISOString(), device: "mac", ...ear.shape, ...step, asked,
    ...(!isTalk && { set: me.set, turn: me.turn, noise: { kind: step.room === "quiet" ? "none" : "talkers" } }),
  };
  const written = keep.saveTake(record);
  const take = ear.begin(async (piece, turn) => { await written; await keep.savePiece(record.id, turn, piece); }, step.kind === "talk" ? talk.LIMIT : Infinity);
  take.record = record;
  take.written.push(written);
  written.catch(() => {});
  return take;
}

/** Somebody pressed Stop while their take was being written down. */
class Left extends Error {}

/**
 * Ends a take and says what was wrong with it, or null. Only a good one is kept.
 * What is wrong with the sentence is a word, and what is wrong with the Mac is thrown.
 */
async function finish(take) {
  const { record } = take;
  const still = async (work) => { const got = await work; if (take.isLeft) throw new Left(); return got; };
  const round = (value) => Math.round(value * 100) / 100;
  // A talk already ended in the sound itself. A button press needs the last
  // word still on its way from the microphone.
  if (record.kind !== "talk") {
    await still(later(AFTER));
    const end = await still(now());
    await still(until(() => take.isLeft || ear.heard() >= end, STALLED));
  }
  const saved = take.end(0);
  // From here on the two are alone. They are listened to at once, however long the film takes.
  const two = isTalk || record.room === "quiet" ? null : ear.begin(async () => {});
  face.records(false);
  try {
    const [{ about, body }] = await still(Promise.all([cut(), saved]));
    const kept = await still(keep.pieces(record.id));
    const alive = take.levels.filter((level) => level > SILENT).length * FRAME;
    // Nothing at all is never a quiet person. It is a microphone that is switched off.
    if (!alive || alive < take.seconds - APART) throw new Error("the microphones gave nothing");
    if (kept.reduce((sum, part) => sum + part.byteLength, 0) !== take.samples * record.channels * record.bits / 8) throw new Error("not all of it is on the disk");
    const heard = isTalk ? null : listenFor(keep.firstOf(kept, record), record.rate);
    const began = about.began - take.from;
    // Nobody whispers 32 letters a second. This is about time, never about words.
    let trouble = take.seconds < (isSample(record) ? SAMPLE : record.text.length / 32) ? "early" : null;
    if (!isTalk && !trouble && take.peaks > CLIPPED) trouble = "close";
    // Beside the talkers it is their voice that has a pitch.
    if (!trouble && record.room === "quiet") trouble = wrong(heard);
    if (trouble === "voice" && record.kind === "aloud") trouble = null;
    const covers = began <= APART && began + about.seconds >= take.seconds - APART && about.pictures >= about.seconds * PICTURES;
    const fits = body.byteLength && about.width === 640 && about.height === 480 && began >= -APART && began + about.seconds <= take.seconds + APART;
    if (!trouble && (!covers || (isTalk && !fits))) trouble = "unfilmed";
    if (!trouble && !(about.faces >= 0.5)) trouble = "unseen";
    if (trouble && (isTalk || record.asked < PATIENCE)) { await keep.drop(record.id); return trouble; }
    if (two) {
      // Every sentence is measured by itself. A phone that locked, rang or reached the end is noticed here.
      const count = Math.round(LISTEN / FRAME);
      await still(until(() => take.isLeft || two.levels.length >= count, LISTEN * 1_000 + STALLED));
      const talkers = measure(two.levels.slice(0, count)).voice;
      if (beside.talkers - talkers > GONE) { await keep.drop(record.id); return "gone"; }
      Object.assign(record.noise, { room: beside.room, talkers: round(talkers), under: round(beside.whisper - talkers) });
    }
    const { voice, room, spoken } = measure(take.levels);
    await still(keep.saveFilm(record.id, body));
    await still(keep.saveTake({
      ...record, state: "ready", seconds: round(take.seconds),
      ...(heard && { pitched: heard.pitched === null ? null : round(heard.pitched), above: round(heard.above) }),
      loudness: { voice: round(voice), room: round(room), spoken: round(spoken), clipped: Math.round(take.peaks * 1e6) / 1e6 },
      film: { ...about, began: Math.round(began * 1e4) / 1e4 }, ...(trouble ? { trouble } : {}),
    }));
    return null;
  } finally { two?.leave(); }
}

/** The first page that isn't done yet, or the end. */
async function next() {
  const mine = shown;
  const had = new Set((await ready()).map(({ at }) => at));
  if (mine !== shown) return;
  const step = steps().find(({ at }) => !had.has(at));
  if (!step) { leave(); return sending(); }
  if (!await listening()) return;
  if (isTalk && step.at === words.talks.length) return show("", {
    inside: [el("h1", {}, say("facesLead")), el("p", { class: "say" }, say("faceHow"))],
    acts: [button("goOn", () => reading(step, 0))], right: pill(say("stop"), paused, "is-quiet"),
  });
  if (isTalk || step.room === "quiet" || step.room === beside?.room) return reading(step, 0);
  // Once the phone talks it only has to be turned up.
  if (beside) loudness(step);
  else talkers(step);
}

function reading(step, asked, trouble = null) {
  const isSilent = step.kind === "silent";
  const timed = step.kind === "talk";
  const ring = isTalk && el("div", {
    class: "ring", role: timed ? "progressbar" : "img", "aria-label": say("recording"),
    "aria-valuenow": timed ? "0" : undefined,
  });
  const done = button("next", finished);
  done.disabled = true;
  const how = step.kind === "face" ? words.faces.find(({ id }) => id === step.face)[language] : say(`${step.kind === "whisper" ? step.room : step.kind}How`);
  const count = isSilent ? el("p", { class: "count" }, String(SILENCE)) : null;
  const hint = el("p", { class: "hint", role: "status" }, trouble ? say(trouble) : "");
  // Whoever sees words says them, so they come when the microphones and the camera run.
  const text = el("p", { class: `words is-coming ${isSample(step) ? "is-long" : ""}` }, step.text);
  show("speaks", {
    inside: [ring || face.node, el("p", { class: "how" }, how), count ?? text, hint],
    acts: isSilent || timed ? [] : [done], small: say("step", { n: step.at + 1, of: steps().length }), right: pill(say("stop"), paused, "is-quiet"),
  });
  const mine = shown;
  setTimeout(async () => {
    if (mine !== shown || !ear) return;
    try {
      const take = await writes(begin(step, asked, () => mine === shown));
      if (mine !== shown || !take) return void (take && writes(discard(take)));
      running = take;
    } catch (error) { return failed(error); }
    if (ring) ring.classList.add("is-recorded");
    else face.records(true);
    text.classList.remove("is-coming");
    done.disabled = false;
    done.focus({ preventScroll: true });
    follow();
  }, SETTLE);

  async function follow() {
    let [heard, since] = [0, performance.now()];
    while (mine === shown && running) {
      if (running.seconds > heard) [heard, since] = [running.seconds, performance.now()];
      else if (performance.now() - since > STALLED) return paused();
      if (timed) {
        const part = Math.min(1, running.seconds / talk.FULL);
        ring.style.setProperty("--fill", `${part}turn`);
        ring.setAttribute("aria-valuenow", Math.floor(part * 100));
        if (part === 1) write(hint, say("finish"));
        if (talk.ends(running)) return finished();
      }
      const left = Math.ceil((isSilent ? SILENCE : LONGEST) - running.seconds);
      if (left <= 0) return isSilent ? finished() : paused("tooLong");
      if (isSilent) write(count, String(left));
      else if (left <= SOON) write(hint, say("soon", { n: left }));
      await new Promise((go) => setTimeout(go, 100));
    }
  }
  function failed(error) {
    console.error(error);
    if (mine === shown) problem(error?.name === "QuotaExceededError" ? "full" : "broken", step);
  }
  async function finished() {
    const take = running;
    if (!take) return;
    running = null;
    ending = take;
    done.disabled = true;
    if (ring) ring.classList.remove("is-recorded");
    write(hint, isTalk || step.room === "quiet" ? "" : say("between"));
    let wrongWith;
    try {
      wrongWith = await writes(finish(take).catch(async (error) => {
        // Half a take is no use to anybody, and nobody knew that it was still here.
        await discard(take);
        throw error;
      }));
    } catch (error) {
      return error instanceof Left ? undefined : failed(error);
    } finally {
      if (ending === take) ending = null;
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
  const [mine, whose] = [shown, me];
  const takes = await ready();
  me.files = (me.files ?? 0) + 1;
  await keep.savePerson(me);
  const parcel = await pack({ person: me.id, number: me.files, signed: me.signed, isTry: place.try, takes, before: [], soundOf: keep.pieces, filmOf: keep.film, round: ROUND });
  // All of it was deleted meanwhile.
  if (mine !== shown) return;
  const send = hands("send", async () => {
    const how = await give(parcel, say("save")).catch(() => { small(say("unsent")); });
    if (!how || whose !== me) return;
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
    show("", { inside: [el("h1", {}, say("deleting"))] });
    // What is still written down would come back to life.
    while (writing.size) await Promise.allSettled([...writing]);
    // Who has made a file has sent it, or may have: their name in it stays until the note is on its way.
    const leaves = [...(me.leaves ?? []), ...(me.files ? [me.id] : [])];
    await keep.forget();
    await forgetFiles();
    me = { ...fresh(), ...(leaves.length ? { leaves } : {}) };
    await keep.savePerson(me);
    if (leaves.length) goodbye();
    else show("", { inside: [el("h1", {}, say("noteTitle"))], acts: [button("done", front)] });
  }), "is-quiet");
  return word;
};

/** Deleted here, and maybe not yet there: the note about it is offered until it was given away, also after the app was closed. */
function goodbye() {
  const [first, ...rest] = me.leaves;
  const note = farewell(first, ROUND);
  const goes = async () => {
    me.leaves = rest.length ? rest : undefined;
    await keep.savePerson(me);
  };
  const on = () => (rest.length ? goodbye() : front());
  show("", {
    inside: [el("h1", {}, say("noteTitle")), el("p", { class: "say" }, say("noteText"))],
    acts: [pill(say("neverSent"), async () => { await goes(); on(); }), hands("noteSend", async () => {
      const how = await give(note, say("save")).catch(() => { small(say("unsent")); });
      if (!how) return;
      await goes();
      show("", { inside: [el("h1", {}, say("noteSent")), el("p", { class: "say" }, say(how === "save" ? "noteSaved" : "noteShared", { file: note.name }))], acts: [button("done", on)] });
    })],
  });
}

// ---------- the beginning ----------

const chance = (count) => Math.floor(Math.random() * count);
/** Which ten sentences, and with which of them the person begins. */
const fresh = () => {
  if (isTalk) return { id: crypto.randomUUID(), language };
  const sets = Object.keys(words.sets);
  const set = sets[chance(sets.length)];
  return { id: crypto.randomUUID(), set, turn: chance(words.sets[set].length) };
};

async function start() {
  if (!isMacApp) return show("", { inside: [el("h1", {}, say("needsApp")), el("p", { class: "say" }, say("needsAppText"))] });
  keep.named(isTalk ? "ramble-talks" : "ramble-whispers");
  me = (await keep.person()) ?? fresh();
  language = me.signed?.language ?? me.language ?? language;
  document.documentElement.lang = language;
  await keep.savePerson(me);
  // A take left open by a page that died is recorded again.
  for (const take of await keep.takes()) if (take.state === "open") await keep.drop(take.id);
  if (me.leaves) goodbye();
  else if (me.sent) thanks("thanks");
  else front();
}

start().catch((error) => {
  console.error(error);
  show("", { inside: [el("h1", {}, say("broken")), el("p", { class: "say" }, say("brokenText"))], acts: [button("tryAgain", () => location.reload())] });
});
