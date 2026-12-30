// A game: a story of twelve pages read aloud, and after every second page
// somebody noisier joins in. Nobody has to turn anything on or off. The page
// says "listen" while the next guest is being measured and "read" while a page
// is open, the words turn to ink as far as the voice comes through, and when it
// is quiet again the next page comes by itself.

import { el, pill, SVG } from "../dom.js";
import { FRAME, mean, measure, percentile, trouble } from "../loud.js";
import { crowd } from "./crowd.js";
import { draw } from "./folk.js";
import { areGone, comer, expected, guestsAt, PAGES, Reader, tune, UNDER } from "./rules.js";

/** The game was left or stands still: whatever waits for something stops waiting. */
class Stopped extends Error {}

/** The loudness of a file of sounds/ at full volume, in dB: all of them are made alike. */
const FULL = -17;
/** What the microphone is taken to hear of a guest before anybody measured it. */
const FIRST_VOLUME = 0.14;
/** Sound needs so long from here to a loudspeaker and back, in moments of the clock. */
const LATE = 9;
/** Nobody reads for so many seconds: the page asks again. */
const NUDGE = 5;
/** A guest who is too quiet is waited for so long, in seconds. */
const PATIENCE = 8;

const FACES = { read: "talks", listen: "hushes", good: "smiles", lost: "sighs" };

/** Twelve small reeds: what came through stands, bent as a voice bends it, what was lost lies. */
export function drawPages(lines, of) {
  const node = document.createElementNS(SVG, "svg");
  node.setAttribute("viewBox", `0 0 ${of * 11} 26`);
  node.setAttribute("class", "pages");
  node.setAttribute("aria-hidden", "true");
  for (let at = 0; at < of; at += 1) {
    const line = lines[at];
    const x = 4 + at * 11;
    const path = document.createElementNS(SVG, "path");
    const tall = line ? 8 + line.height * 16 : 0;
    path.setAttribute("d", !line ? `M${x} 25v-4` : line.verdict === "lost" ? `M${x - 3} 24.5h8` : `M${x} 25Q${x} ${25 - tall * 0.6} ${x + 4.5} ${25 - tall}`);
    path.setAttribute("class", line ? `is-${line.verdict}` : at === lines.length ? "is-next" : "");
    node.append(path);
  }
  return node;
}

/**
 * Runs a game on the page. The app gives it everything that isn't the game:
 *
 *   say, show        words, and one thing on the page
 *   stage            the field: see stage.js
 *   listening()      opens the microphone, false when a page about that is shown instead
 *   ear()            the open microphone
 *   begin(record), finish(), discard()   a take, and what becomes of it
 *   learned(pace)    how fast this person reads
 *   ended(lines)     all pages are read
 *   leave()          the person wants to stop
 *
 * Gives { pause, resume, close, wind, loudOf }.
 */
export function play(app, { story, language, pace = null }) {
  const { say, show, stage } = app;
  const lines = [];
  const of = story.pages.length;
  const sounds = crowd(language);
  let at = 0;
  let life = 0;
  let ear = null;
  let take = null;
  let room = -70;
  let voice = null;
  let way = null; // from the loudspeaker to the microphone, in dB
  let isAlone = false; // the guests can't be heard here, so the rest is read in quiet
  let over = 0; // how far the voice stands over the noise now, 0...1
  let onTick = null;
  const played = [];
  const voices = [];
  const paces = [];

  // ---------- time ----------

  const clock = setInterval(() => {
    if (!ear) return;
    played.push(sounds.played());
    if (played.length > LATE) played.shift();
    onTick?.();
  }, FRAME * 1000);
  const wait = (seconds) => {
    const mine = life;
    return new Promise((go, gone) => setTimeout(() => (mine === life ? go() : gone(new Stopped())), seconds * 1000));
  };
  /** What the microphone hears for so long, while nobody speaks. */
  async function hear(seconds) {
    ear.forget();
    await wait(seconds);
    return ear.recent(seconds);
  }

  // ---------- the page ----------

  const face = draw("face");
  let look = "listen";
  const makeFace = (next) => {
    look = next;
    for (const [name, part] of Object.entries(FACES)) face.parts[part].style.display = name === next ? "" : "none";
  };
  const cue = el("span", {});
  const cueRow = el("div", { class: "cue" }, face.node, cue);
  const hint = el("p", { class: "hint", role: "status" });
  const tell = (words) => { if (hint.textContent !== words) hint.textContent = words; };

  const stop = () => pill(say("stop"), app.leave, "is-quiet");
  const stand = (state, words, more) => {
    makeFace(state);
    cue.textContent = words;
    show("plays", { ...more, middle: drawPages(lines, of), right: stop() });
    document.body.classList.toggle("is-listening", state === "listen");
  };

  const guests = () => (isAlone ? [] : guestsAt(at));
  /** Whoever makes noise is awake, whoever has lost sleeps. */
  const people = (playing = guests()) => stage.show(guestsAt(at), { playing });

  // ---------- listening ----------

  /** Before the first page: how quiet it is here. */
  async function theRoom() {
    stage.show([]);
    stand("listen", say("listen"), { inside: [cueRow, el("h1", {}, say("roomTitle")), el("p", { class: "say" }, say("roomText")), hint] });
    tell("");
    await wait(0.4);
    room = percentile(await hear(1.7), 0.5);
  }

  /** Somebody joins in, and is made just loud enough. */
  async function comes(guest) {
    const last = lines.slice(-PAGES).some((line) => line.verdict === "through") ? guestsAt(at).at(-2) ?? "quiet" : null;
    const under = UNDER[guest];
    const loud = voice ?? room + 25;
    const names = guestsAt(at);
    over = 0;
    stand("listen", say("listen"), {
      inside: [cueRow, last ? el("p", { class: "say" }, say(`beaten.${last}`)) : null, el("h1", {}, say(`comes.${guest}`)), hint],
    });
    tell("");
    people(names);
    let volume = way === null ? FIRST_VOLUME : Math.min(1, Math.max(0.01, 10 ** ((loud - under - way - FULL) / 20)));
    sounds.volume(volume, 0.5);
    await sounds.enter(names);
    await wait(1.1);
    let waited = 0;
    for (let turn = 0; ; turn += 1) {
      const heard = mean(await hear(0.6));
      const now = tune({ heard, room, voice: loud, volume, under });
      // At full volume nothing can change, which doesn't make it loud enough.
      const isRight = now.isThere && (now.isEnough || volume < 1) && Math.abs(20 * Math.log10(now.volume / volume)) < 2.5;
      if (now.isThere) tell(now.isEnough || volume < 1 ? "" : say("louder"));
      if (isRight || (now.isThere && !now.isEnough && volume === 1 && waited > PATIENCE) || (turn > 5 && now.isThere && now.isEnough)) break;
      if (!now.isThere && volume === 1 && (await missing(guest)) === "alone") return;
      if (volume === 1) waited += 0.85;
      volume = now.volume;
      sounds.volume(volume);
      await wait(0.25);
    }
    // What of them arrives here, for telling the voice from it.
    const [from, to] = [[], []];
    onTick = () => from.push(played.at(-1));
    to.push(...await hear(0.7));
    onTick = null;
    way = mean(to) - mean(from);
  }

  /** Nothing of the guests arrives: the sound is off, or they play in headphones. */
  function missing(guest) {
    const mine = life;
    return new Promise((go, gone) => {
      stand("lost", say("trouble"), {
        inside: [cueRow, el("h1", {}, say(`missing.${guest}`)), el("p", { class: "say" }, say("missingText")), hint],
        acts: [pill(say("alone"), () => { isAlone = true; sounds.volume(0); people([]); done("alone"); })],
      });
      const done = (what) => { clearInterval(look_); if (mine !== life) return gone(new Stopped()); go(what); };
      sounds.volume(1);
      ear.forget();
      const look_ = setInterval(() => {
        if (mine !== life) return done();
        const heard = ear.recent(0.7);
        if (heard.length < 10 || mean(heard) < room + 5) return;
        // It can be heard again: as loud as it was before, and not as loud as it goes.
        stand("listen", say("listen"), { inside: [cueRow, el("h1", {}, say(`comes.${guest}`)), hint] });
        done("there");
      }, 200);
    });
  }

  // ---------- reading ----------

  /** Shows page `at` and waits until it is read. Gives what became of it: through, lost, again or gone. */
  function reads(text, hintNow) {
    const mine = life;
    const names = guests();
    const isQuiet = !names.length;
    const reader = new Reader(text, pace);
    const words = text.split(/(\s+)/).map((part) => (part.trim() ? el("span", {}, part) : part));
    const spans = words.filter((part) => typeof part !== "string");
    return new Promise((go, gone) => {
      let seen = 0;
      let inked = 0;
      let away = 0;
      const heard = [];
      const wanted = [];
      const end = (what) => {
        onTick = null;
        if (mine !== life) return gone(new Stopped());
        over = 0;
        go({ what, reader });
      };
      stand("read", say("readAloud"), {
        inside: [cueRow, el("p", { class: "words", lang: language, id: "words" }, words), hint],
        acts: [pill(say("again"), () => end("again")), pill(say("next"), () => end(reader.heard >= 0.4 ? reader.judged : "lost"), "is-next")],
      });
      tell(hintNow);
      people(names);
      const place = isQuiet ? null : sounds.place();
      take = app.begin({
        kind: "read", language, text, name: story.names?.[at] ?? `${language}-${story.id}-${at + 1}`,
        game: { story: story.id, page: at + 1, guests: names },
        noise: isQuiet ? { kind: "none" } : {
          ...place.at(-1), share: undefined, from: "this", verdict: "good", volume: Math.round(sounds.volume() * 1000) / 1000,
          level: Math.round((FULL + 20 * Math.log10(sounds.volume()) + way) * 10) / 10, all: place,
        },
      });
      onTick = () => {
        if (mine !== life) return end();
        const noise = isQuiet ? room : expected(played, way, room);
        for (const level of take.levels.slice(seen)) {
          reader.feed(level, noise, isQuiet);
          heard.push(level);
          wanted.push(noise);
        }
        seen = take.levels.length;
        while (heard.length > 1.2 / FRAME) { heard.shift(); wanted.shift(); }
        const loud = reader.isVoice ? Math.min(1, Math.max(0, (heard.at(-1) - noise) / 24)) : 0;
        over = loud > over ? loud : over * 0.82;
        while (inked < reader.inked) spans[inked++].className = "is-ink";
        if (!isQuiet) {
          away = heard.length > 20 && areGone({ heard, wanted: mean(wanted), room }) ? away + 1 : 0;
          if (away > 0.6 / FRAME) return end("gone");
        }
        // Too little for a verdict also means: nobody will ever say what became of this page.
        if (reader.waited > NUDGE && reader.heard < 0.4 && !reader.isVoice) tell(say(isQuiet ? "nudge" : "nudgeLoud"));
        else if (reader.isVoice) tell("");
        if (reader.verdict) end(reader.verdict);
      };
    });
  }

  /** Reads page `at` until something has come of it. */
  async function page() {
    const text = story.pages[at];
    let hintNow = "";
    let isSecond = false;
    for (;;) {
      const { what, reader } = await reads(text, hintNow);
      const mine = take;
      take = null;
      const { voice: loud } = measure(mine.levels);
      const wrong = guests().length ? null : trouble({ levels: mine.levels, peaks: mine.peaks, text: "" });
      if (what === "gone") {
        await app.discard(mine);
        if (await missing(guests().at(-1)) === "there") await comes(guests().at(-1));
        continue;
      }
      if (what === "again" || (!isSecond && (what === "lost" || ["silent", "close"].includes(wrong)))) {
        await app.discard(mine);
        hintNow = what === "again" ? "" : say(wrong === "silent" ? "silent" : wrong === "close" ? "tooClose" : guests().length ? `lost.${guests().at(-1)}` : "heardLittle");
        isSecond = what !== "again" || isSecond;
        await wait(0.15);
        continue;
      }
      app.finish(mine);
      lines.push({ verdict: what, height: reader.height, guests: guests().length });
      if (what === "through" && !guests().length) {
        paces.push(reader.read);
        pace = percentile(paces.slice(-4), 0.5);
        app.learned(pace);
        voices.push(loud);
        voice = mean(voices);
      }
      for (const span of document.querySelectorAll("#words span")) if (what === "through") span.className = "is-ink";
      makeFace(what === "through" ? "good" : "lost");
      cue.textContent = say(what === "through" ? "through" : "lost");
      document.querySelector(".pages")?.replaceWith(drawPages(lines, of));
      await wait(0.75);
      return;
    }
  }

  async function run() {
    try {
      if (!(await app.listening())) return;
      ear = app.ear();
      stage.live(true);
      sounds.wake();
      if (!at) await theRoom();
      else if (guests().length && !comer(at)) await comes(guests().at(-1));
      while (at < of) {
        const guest = comer(at);
        // The next one is on the way while this one is read.
        const later = guestsAt(at + PAGES).at(-1);
        if (later) sounds.load(later).catch(() => {});
        if (guest && !isAlone) await comes(guest);
        else if (guest) people([]);
        await page();
        at += 1;
      }
      sounds.volume(0, 1.2);
      stage.show(guestsAt(of - 1), { playing: [] });
      app.ended(lines);
    } catch (error) {
      if (!(error instanceof Stopped)) app.failed(error);
    }
  }

  function halt() {
    life += 1;
    onTick = null;
    over = 0;
    sounds.volume(0, 0.3);
    const mine = take;
    take = null;
    ear = null;
    if (mine) app.discard(mine);
  }

  run();
  return {
    /** The microphone went away. The page that was open is read again as a whole. */
    pause: halt,
    resume: run,
    close() { halt(); clearInterval(clock); sounds.close(); },
    /** The voice as wind, 0...1. */
    wind: () => {
      if (look === "read") face.parts.talks.setAttribute("transform", `translate(60 84) scale(${(0.7 + over * 0.4).toFixed(2)} ${(0.14 + over * 1.2).toFixed(2)}) translate(-60 -84)`);
      return over;
    },
    loudOf: (name) => sounds.loud(name),
  };
}
