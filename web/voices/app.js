// The app: a story to read aloud while somebody noisier joins in, a talk about
// anything, and a way to give away what was said. One page that shows one thing
// at a time.

import { change, el, fill, pill, question, SVG } from "./dom.js";
import { play } from "./game/play.js";
import { postcard } from "./game/postcard.js";
import { GUESTS, PAGES, result } from "./game/rules.js";
import { stage } from "./game/stage.js";
import * as keep from "./keep.js";
import { growDays } from "./look/field.js";
import { measure } from "./loud.js";
import { open } from "./microphone.js";
import { offer } from "./offer.js";
import { farewell, fitting, give, pack, shareable, way } from "./parcel.js";
import { choose, topic } from "./plan.js";
import { forgetFiles, isMacApp } from "./shell.js";
import { HIGH, signature, WIDE } from "./signature.js";

const json = async (path) => (await fetch(new URL(path, import.meta.url))).json();
const [allWords, consent, offers, place, ...told] = await Promise.all(
  ["texts/words.json", "texts/consent.json", "texts/offer.json", "place.json", ...["ru", "en"].flatMap((one) => [`game/stories-${one}.json`, `texts/sentences-${one}.json`, `texts/topics-${one}.json`])].map(json),
);
const texts = Object.fromEntries(["ru", "en"].map((one, turn) => [one, { stories: told[turn * 3], sentences: told[turn * 3 + 1], topics: told[turn * 3 + 2] }]));

/** A talk is cut here into another take, and nobody notices. */
const LONG_TALK = 300;
/** After so many seconds a talk is plenty. */
const PLENTY = 60;
/** So many days a recording that was sent stays here, in case the file gets lost. */
const SPARE = 30;
/** The story that is put together from single sentences: it is another one every time. */
const MIXED = "mixed";

const agent = navigator.userAgent;
const isPad = /Macintosh/.test(agent) && navigator.maxTouchPoints > 1;
const device = /iPhone/.test(agent) ? "iphone" : isPad || /iPad/.test(agent) ? "ipad" : /Android/.test(agent) ? "android" : /Macintosh/.test(agent) ? "mac" : /Windows/.test(agent) ? "windows" : "linux";

const page = document.getElementById("page");
const foot = document.getElementById("foot");
const middle = document.getElementById("middle");
const corner = document.getElementById("corner");
/** The field: the voice is its wind, and who makes noise stands in it. */
const field = stage(document.getElementById("stage"), { wind: () => game?.wind() ?? ear?.level() ?? 0, loudOf: (name) => game?.loudOf(name) ?? 0 });

let me = null;
let language = "en"; // of the page
let ear = null;
let game = null; // the game that runs
let now = {}; // the talk that runs, and what the microphone's page goes back to
let days = null;
let awake = null;

// ---------- words ----------

const say = (id, values = {}) => (allWords[language][id] ?? id).replace(/\{(\w+)\}/g, (whole, name) => values[name] ?? whole);
const count = (id, n, more = {}) => {
  const form = new Intl.PluralRules(language).select(n);
  return say(`${id}#${form}` in allWords[language] ? `${id}#${form}` : `${id}#other`, { ...more, n: new Intl.NumberFormat(language).format(n) });
};

function speak(next) {
  language = next;
  document.documentElement.lang = next;
  document.title = say("title");
}

// ---------- the page ----------

let shown = 0;
/**
 * Shows one thing. `look` is a class of the body: "grows" has the field at the
 * foot, "plays" too and a game above it, "counts" the field of what was given,
 * "reads" is a page to read.
 */
function show(look, { inside, acts = [], small = "", middle: between = null, right = null }) {
  shown += 1;
  document.body.className = `window ${look}`;
  field.rest(!["grows", "plays"].includes(look));
  if (look !== "plays") field.show([]);
  page.replaceChildren(...inside.filter(Boolean));
  foot.replaceChildren(...[acts.length ? el("div", { class: "acts" }, acts) : null, el("p", { class: "small", role: "status" }, small)].filter(Boolean));
  middle.replaceChildren(...[between].filter(Boolean));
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
  foot.querySelector(".is-ink:not(:disabled), .is-next")?.click();
});

const tabs = (again) => el("div", { class: "tabs" }, [["ru", "Русский"], ["en", "English"]].map(([one, words]) =>
  el("button", { type: "button", class: "tab", lang: one, "aria-pressed": String(one === language), onclick: async () => { speak(one); me.language = one; await keep.savePerson(me); again(); } }, words)));

/** While a person reads or talks the screen stays on. */
async function stayAwake(on) {
  if (!on) { awake?.release().catch(() => {}); awake = null; return; }
  try { awake ??= await navigator.wakeLock?.request("screen"); } catch { awake = null; }
  awake?.addEventListener("release", () => { awake = null; }, { once: true });
}

// ---------- the first page, and the game ----------

/** All takes that count, the newest last. */
const given = async () => (await keep.takes()).filter((take) => take.state !== "open").sort((one, two) => (one.time < two.time ? -1 : 1));

/** Where the voice stays. A window that keeps nothing can't share either: nobody could take it back from there. */
const whereItStays = () => say(keep.lasts() ? "frontKeeps" : me.isInvited ? "forgetsInvited" : "forgets");

/** So often each sentence and each topic was recorded. */
async function used() {
  const times = {};
  for (const { name, part } of await given()) if (!part) times[name] = (times[name] ?? 0) + 1;
  return times;
}

/** So often each story was read, in the language of the page. */
const played = () => me.game?.[language]?.done ?? {};
/** The first of those that were read the fewest times. */
function nextStory() {
  const all = [...texts[language].stories.map(({ id }) => id), MIXED];
  const times = (id) => played()[id] ?? 0;
  const least = Math.min(...all.map(times));
  return all.find((id) => times(id) === least);
}
async function storyOf(id) {
  if (id !== MIXED) return texts[language].stories.find((one) => one.id === id);
  const count = (GUESTS.length + 1) * PAGES;
  const chosen = choose(texts[language].sentences, language, count, await used());
  return { id, title: say("mixed"), pages: chosen.map(({ text }) => text), names: chosen.map(({ name }) => name) };
}

async function front(id = nextStory()) {
  closeEar();
  endGame();
  await Promise.all(saving);
  const best = me.game?.best;
  const word = change(id, [...texts[language].stories.map((one) => [one.id, one.title]), [MIXED, say("mixed")]], (next) => front(next));
  const isSomething = (await given()).length > 0;
  show("plays", {
    inside: [
      el("h1", {}, say("front")), el("p", { class: "say" }, say("frontText")),
      el("p", { class: "say" }, fill(allWords[language].frontStory, { word })),
      best ? el("p", { class: "how" }, say("frontBest", best)) : null,
    ],
    acts: [pill(say("talk"), startTalk), pill(say("playGame"), async () => startGame(await storyOf(id)), "is-ink")],
    small: whereItStays(),
    right: [tabs(() => front(id)), isSomething || me.signed ? pill(say("mine"), home, "is-quiet") : null],
  });
  // Whoever is waiting for you looks out of the reeds.
  field.show(["goose"], { playing: [], peeks: { goose: 0.94 } });
}

function endGame() {
  game?.close();
  game = null;
}

/** Everything a game needs that isn't the game: see game/play.js. */
function startGame(story) {
  closeEar();
  endGame();
  const takes = [];
  now = { again: () => game.resume() };
  game = play({
    say, show, stage: field, listening, ear: () => ear, leave: () => front(story.id),
    begin: (one) => begin(one),
    finish(take) { takes.push(take.record.id); return finish(take); },
    discard,
    learned: (pace) => { me.pace = pace; keep.savePerson(me); },
    ended: (lines) => ended(story, lines, takes),
    failed(error) { console.error(error); game?.pause(); problem(say("broken"), now.again); },
  }, { story, language, pace: me.pace });
}

/** What came of a game. First the person's own result, and the offer to share at the end. */
async function ended(story, lines, takes, isNew = true) {
  closeEar();
  const { through, of, beaten } = result(lines);
  const before = me.game?.best;
  const isBest = isNew ? through > (before?.n ?? 0) : me.game.isBest;
  if (isNew) {
    const done = { ...played(), [story.id]: (played()[story.id] ?? 0) + 1 };
    me.game = { ...me.game, [language]: { done }, best: isBest ? { n: through, of } : before, isBest };
    await keep.savePerson(me);
  }
  await Promise.all(saving);
  const mine = (await given()).filter((take) => takes.includes(take.id) && take.state === "ready");
  const again = () => ended(story, lines, takes, false);
  const press = (words, then) => el("button", { type: "button", class: "change", onclick: then }, words);
  show("plays", {
    inside: [
      el("h1", {}, say(beaten.includes("goose") ? "endAll" : "endSome")),
      el("p", { class: "say" }, `${count("endText", through, { of })}${isBest ? ` ${say("endBest")}` : ""}`),
      story.end ? el("p", { class: "say" }, press(say("tellTitle"), () => startTale(story, again))) : null,
      keep.lasts() && shareable(mine).length ? el("p", { class: "say" }, `${say("shareText")} `, press(say("shareYes"), () => share(mine, again))) : null,
    ],
    acts: [
      pill(say("keepPicture"), async () => give(await postcard({ lines, beaten, title: story.title, words: { head: say(beaten.includes("goose") ? "cardAll" : "cardSome"), text: count("endText", through, { of }), game: say("title") } }), say("saveFile")).catch(troubled)),
      pill(say("nextStory"), async () => startGame(await storyOf(nextStory())), "is-ink"),
    ],
    // Whoever sings wants to be named.
    small: beaten.includes("radio") ? say("credits") : "",
    right: pill(say("done"), () => front(), "is-quiet"),
  });
  // They all sleep now: it was a long story.
  field.show(GUESTS.slice(0, Math.floor((lines.length - 1) / PAGES)), { playing: [] });
}

/** Gives away what was read just now. Who was invited signs the papers, anybody else gets one page with one tick. */
async function share(takes, back) {
  endGame();
  if (me.isInvited) return me.signed ? sending(takes) : signing(() => sending(takes), back);
  me.guest ??= crypto.randomUUID();
  await keep.savePerson(me);
  offer({
    takes, texts: offers, language, place, person: me.guest, number: (me.files ?? 0) + 1, soundOf: keep.pieces, show, kept: back,
    before: (await given()).filter((take) => take.state !== "ready").map((take) => take.id),
    async shared(part) {
      me.files = (me.files ?? 0) + 1;
      await keep.savePerson(me);
      for (const take of part) await keep.saveTake({ ...take, state: "sent", sent: new Date().toISOString() });
    },
  });
}

// ---------- signing ----------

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

/** The papers of a person who was invited, one after the other, and `then` what they are for. */
function signing(then, back, done = [], name = "") {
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
    if (all.length < consent[language].documents.length) return signing(then, back, all, written);
    me = { ...me, signed: { version: consent.version, language, name: written, documents: all } };
    await keep.savePerson(me);
    then();
  }

  show("reads", {
    inside: [
      el("p", { class: "say" }, say(done.length ? "secondDocument" : "firstDocument")),
      paper(document_), el("hr"),
      el("form", { class: "signs", onsubmit: (event) => { event.preventDefault(); sign(); } }, input, el("div", { class: "sign-here" }, svg, here, wipe), hint, el("button", { class: "pill is-ink" }, say("sign"))),
    ],
    right: [done.length ? null : tabs(() => signing(then, back, done, input.value)), pill(say("back"), back, "is-quiet")],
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
  show("reads", {
    inside: [
      ...documents.flatMap((one) => [el("article", { class: "paper" }, el("h2", {}, one.title), one.text.split("\n\n").map((text) => el("p", {}, text)), lines(one.signature, "signature"), el("p", { class: "how" }, say("signedOn", { name, date: dated(one.time) }))), el("hr")]),
      el("div", { class: "row" }, pill(say("keepCopy"), keepCopy)),
    ],
    right: pill(say("back"), home, "is-quiet"),
  });
}

/** Deletes everything here. What was sent is deleted by a note that the person sends after it. */
async function eraseAll() {
  const wasSent = (await given()).some((take) => take.state !== "ready");
  const leaves = wasSent ? [me.signed ? me.id : null, me.guest].filter(Boolean) : [];
  await keep.forget();
  await forgetFiles();
  me = { id: crypto.randomUUID(), language: me.language, game: me.game, isInvited: me.isInvited, ...(leaves.length ? { leaves } : {}) };
  await keep.savePerson(me);
  if (leaves.length) goodbye();
  else front();
}

function goodbye() {
  const [first, ...rest] = me.leaves;
  const note = farewell(first);
  const isShared = way(note) === "share";
  show("", {
    inside: [el("h1", {}, say("noteTitle")), el("p", { class: "say" }, say(isShared ? "noteShare" : "noteSave", { file: note.name }))],
    acts: [pill(say(isShared ? "noteSend" : "saveFile"), async () => {
      if (!(await give(note, say("saveFile")).catch(troubled))) return;
      me.leaves = rest.length ? rest : undefined;
      await keep.savePerson(me);
      if (rest.length) return goodbye();
      show("", { inside: [el("h1", {}, say("deleted")), el("p", { class: "say" }, say("deletedText"))], acts: [pill(say("done"), () => front(), "is-ink")] });
    }, "is-ink")],
  });
}

// ---------- my voice ----------

/** What this device holds, and how to give it away or delete it. */
async function home() {
  closeEar();
  endGame();
  await Promise.all(saving);
  const all = await given();
  const minutes = Math.floor(all.reduce((sum, take) => sum + take.seconds, 0) / 60);
  const [waiting, spare] = ["ready", "sent"].map((state) => all.filter((take) => take.state === state));
  const isOut = waiting.length < all.length;
  const send = () => (me.signed ? sending(waiting) : signing(() => sending(waiting), home));
  const erase = pill(say(isOut && me.guest ? "takeBack" : "deleteAll"), () => question(erase, { title: say("deleteSure"), text: say(isOut ? "deleteText" : "deleteOnly"), yes: say("deleteYes"), no: say("deleteNo") }, eraseAll), "is-danger");
  show("counts", {
    inside: [
      el("h1", {}, minutes ? count("homeMinutes", minutes) : say(all.length ? "homeSoon" : "homeFirst")),
      el("p", { class: "say" }, !keep.lasts() ? whereItStays() : say(!isOut ? "onlyHere" : waiting.length ? "someHere" : "allSent")),
    ],
    acts: [all.length ? erase : null, me.isInvited && waiting.length && keep.lasts() ? pill(say("send"), send, "is-ink") : pill(say("playGame"), () => front(), "is-ink")].filter(Boolean),
    right: [me.signed ? pill(say("signed"), signedPage, "is-quiet") : null, pill(say("back"), () => front(), "is-quiet")],
  });
  if (me.isInvited && !waiting.length && spare.length) page.querySelector(".say").append(" ", el("button", { type: "button", class: "change", onclick: () => sending(spare) }, say("sendAgain")));
  if (all.length) days = growDays(document.getElementById("given"), all.slice(-90).map((take) => Math.round(take.seconds * 10)));
}

// ---------- sending ----------

/** A file could not be given away: it is still here, so another press may do. */
const troubled = () => small(say("broken"));

/** Makes a file of `takes` and gives it away. What doesn't fit goes into the next one. */
async function sending(takes) {
  // What was read before the papers were signed is given with them now.
  const part = fitting(takes).map((take) => ({ ...take, consent: me.signed.version }));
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

// ---------- the microphone, and what it hears ----------

document.addEventListener("visibilitychange", () => { if (!document.hidden && ear) stayAwake(true); });

function closeEar() {
  game?.pause();
  ear?.close();
  ear = null;
  field.live(false);
  clearInterval(now.clock);
  stayAwake(false);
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
    problem(say(words), now.again);
    return false;
  }
  navigator.storage?.persist?.().catch(() => {});
  stayAwake(true);
  field.live(true);
  return true;
}

function problem(words, again) {
  closeEar();
  show("grows", { inside: [el("h1", {}, words)], acts: [pill(say("tryAgain"), again, "is-ink")], right: pill(say("stop"), () => front(), "is-quiet") });
}

/** The microphone went away by itself, or the page was left. */
async function paused() {
  const { take, again } = now;
  now.take = null;
  // The game reads its page again as a whole. A talk goes on where it was.
  closeEar();
  show("grows", {
    inside: [el("h1", {}, say("paused")), el("p", { class: "say" }, say("pausedText"))],
    acts: [pill(say("resume"), again, "is-ink")],
    right: pill(say("stop"), () => front(), "is-quiet"),
  });
  if (!take) return;
  if (take.seconds < 1) return discard(take);
  take.record.cut = true;
  if (await finish(take, 0)) now.part = (take.record.part ?? 0) + 1;
}

/** Begins a take of what is on the page. */
function begin(one) {
  const record = {
    id: crypto.randomUUID(), state: "open", version: 1, app: isMacApp ? "mac" : "web",
    time: new Date().toISOString(), device, ...ear.shape, noise: { kind: "none" }, ...one,
  };
  const written = keep.saveTake(record);
  const take = ear.begin(async (piece, turn) => {
    await written;
    // A full disk is said at once, not at the end of a long talk.
    await keep.savePiece(record.id, turn, piece).catch((error) => { unkept(record, error); throw error; });
  });
  take.record = record;
  take.written.push(written);
  written.catch((error) => unkept(record, error));
  return take;
}

async function discard(take) {
  await take.leave();
  await keep.drop(take.record.id).catch(() => {});
}

const saving = new Set();
/** Ends a take and keeps it. Says false when this device could not. */
function finish(take, after) {
  const saved = (async () => {
    try {
      await take.end(after);
      const { voice, room, spoken } = measure(take.levels);
      const whole = (value) => Math.round(value * 10) / 10;
      await keep.saveTake({ ...take.record, state: "ready", seconds: whole(take.seconds), loudness: { voice: whole(voice), room: whole(room), spoken: whole(spoken), clipped: Math.round(take.peaks * 1e6) / 1e6 } });
      return true;
    } catch (error) {
      unkept(take.record, error);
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
  now.take = null;
  problem(say(error?.name === "QuotaExceededError" ? "full" : "broken"), now.again);
  await rescue(record).catch(() => {});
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

// ---------- talking ----------

async function startTalk() {
  const times = await used();
  const next = () => {
    const one = topic(texts[language].topics, language, times);
    times[one.name] = (times[one.name] ?? 0) + 1;
    talking(one, { other: next, back: () => front() });
  };
  next();
}
/** What happens after the last page of a story: only the person knows. */
function startTale(story, back) {
  endGame();
  const [text, ...asks] = story.end;
  talking({ language, text, asks, name: `${language}-${story.id}-end` }, { back });
}

function talking(one, { other = null, back }) {
  closeEar();
  const { language: spoken, name, text, asks } = one;
  const how = el("p", { class: "how" }, say(other ? "talkHow" : "tellHow"));
  const start = pill(say("talkStart"), talk, "is-ink");
  now = { part: now.name === name ? now.part : 0, name, again: () => talking(one, { other, back }) };
  show("grows", {
    inside: [how, el("p", { class: "words", lang: spoken }, text), el("ul", { class: "asks-list", lang: spoken }, asks.map((ask) => el("li", {}, ask)))],
    acts: [other ? pill(say("otherTopic"), other) : null, start].filter(Boolean),
    right: pill(say("back"), back, "is-quiet"),
  });
  const take = () => begin({ kind: "talk", language: spoken, name, text, ...(now.part ? { part: now.part } : {}) });

  async function talk() {
    for (const button of foot.querySelectorAll("button")) button.disabled = true;
    if (!(await listening())) return;
    now.take = take();
    const main = pill(say("done"), finished, "is-ink");
    foot.querySelector(".acts").replaceChildren(main);
    main.focus({ preventScroll: true });
    let before = 0;
    now.clock = setInterval(() => {
      if (!ear || !now.take) return clearInterval(now.clock);
      const seconds = Math.floor(before + now.take.seconds);
      small(`${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`);
      if (seconds >= PLENTY) how.textContent = say("talkEnough");
      if (now.take.seconds < LONG_TALK) return;
      const last = now.take;
      before += last.seconds;
      now.part = (now.part ?? 0) + 1;
      now.take = take();
      finish(last, 0);
    }, 250);

    async function finished() {
      clearInterval(now.clock);
      const last = now.take;
      now.take = null;
      main.disabled = true;
      if (last.seconds < 2) { await discard(last); return back(); }
      if (!(await finish(last))) return;
      now.name = null;
      closeEar();
      show("grows", {
        inside: [el("h1", {}, say("talkKept")), el("p", { class: "say" }, whereItStays())],
        acts: [other ? pill(say("otherTopic"), startTalk) : null, pill(say("done"), back, "is-ink")].filter(Boolean),
      });
    }
  }
}

// ---------- the beginning ----------

/** Takes that a page left open when it died: a talk is kept, a sentence is read again. */
async function recover() {
  for (const take of (await keep.takes()).filter((one) => one.state === "open")) await rescue(take);
}

async function start() {
  me = (await keep.person()) ?? {};
  me.id ??= crypto.randomUUID();
  // Who was invited to teach Ramble comes by a link that says so.
  if (location.hash === "#invited") { me.isInvited = true; await keep.savePerson(me); }
  speak(me.language ?? (/^ru\b/i.test(navigator.language) ? "ru" : "en"));
  if (me.leaves) return goodbye();
  // Another tab may be recording: what it holds is not lost.
  const isAlone = await new Promise((done) => {
    if (!navigator.locks) return done(true);
    navigator.locks.request("ramble-voices", { ifAvailable: true }, (lock) => { done(Boolean(lock)); return lock ? new Promise(() => {}) : undefined; }).catch(() => done(true));
  });
  if (isAlone) await recover();
  await makeRoom(SPARE);
  front();
}

start().catch((error) => {
  console.error(error);
  show("", { inside: [el("h1", {}, say("broken"))], acts: [pill(say("tryAgain"), () => location.reload(), "is-ink")] });
});
