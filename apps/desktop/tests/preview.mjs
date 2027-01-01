// The app's pages in a browser, without the app.
//
//   node apps/desktop/tests/preview.mjs [port]      (8377 unless given, 0 for any that is free)
//
// Serves ui/ on localhost, under the same content policy the app sends, with a
// stand-in for the app's own side: the real language tables, and made-up
// answers for everything else. It is for looking at a page in every language
// and state; it ships with nothing and records nothing.
//
// What a page shows is chosen in its address:
//
//   /index.html?language=ru          the person's choice (none: the system's)
//             &system=he-IL,en-US    the system's languages, first first
//             &model=ready           missing (default), ready, previous, damaged
//             &first=1               a first run: the welcome. Nothing was said yet
//             &said=1                and with first, somebody who has dictated and
//                                    left the setup half way
//             &started=1             a first run that got past its welcome
//             &microphone=off        ready (default), off (Windows' switch),
//                                    missing; Open Settings turns it on
//             &notices=notice.clipboardOnly,notice.slowProcessor,
//                      notice.keyStopped, notice.historyDamaged (and
//                      settings-, dictionary-, devices-, numbersDamaged)
//             &nokey=1               a session that cannot watch a key
//                                    (Wayland: notice.noKey comes with it)
//             &portal=1              a Wayland desktop that has not asked yet:
//                                    it gives Ctrl+Super+Space, and Pause when
//                                    it is asked for other keys
//             &stall=1               a download that stops arriving halfway
//             &refuse=1              a system that refuses start at sign-in
//             &empty=1               no history yet
//             &window=20             Continue's window closes in 20 seconds
//             &never=1               a History that keeps nothing
//             &chosenMicrophone=usb  the microphone the person chose: usb,
//                                    built-in, headset, or one that is gone
//             &deaf=1                this computer's sound does not arrive
//             &silent=1              no words come while somebody talks
//             &voicelock=on          Voice Lock: not taught and off (default),
//                                    on, unreadable, missing (its model),
//                                    learning (on, and the voice not known
//                                    yet), gone (on, and its model missing)
//             &numbers=none          nothing said yet; few: 34 words, today
//             &teach=fails           a disk that cannot keep the voice (tooQuiet,
//                                    tooNoisy, anotherVoice, silence: what is
//                                    wrong with every line that is read)
//             &terms=5000            that many words in the dictionary, or 0
//             &failed=1              a dictation that came to no words (again:
//                                    trying it again hears nothing either,
//                                    locked: Only me kept just the sound)
//             &othervoice=1          Voice Lock holds a take recorded here
//             &emptied=1             clean-up takes back all of a take
//                                    recorded here
//             &devices=known         two devices that were added (adding,
//                                    comparing, waiting: steps of adding one;
//                                    lost, noNetwork, needsUpdate: what goes
//                                    wrong)
//             &recording=failed      where the words of the recording stand:
//                                    live, partial, failed, waitingForModel
//             &many=2000             that many dictations more, short and long
//             &recordings=50         that many recordings more
//             &hour=1                an hour of a recording, with its 9,000 words
//                                    (3: three hours)
//             &moments=1             moments that were marked in the recordings
//             &ended=crashRecovered  how the recordings ended: diskFull,
//                                    writeFailed, applicationQuit
//             &onesided=1            the other side never arrived in them
//             &lecture=1             an hour of a dictation, in one paragraph and
//                                    in many, and one whose sound is gone
//             &long=1                a dictation long enough for tabs over it
//             &broken=1              no clipboard, no speakers, and a disk
//                                    nothing can be written to
//             &notray=1              a desktop without a tray, as GNOME
//             &noplayerctl=1         a Linux that cannot pause its players
//             &key=rightAlt          the dictation key: rightControl (default),
//                                    rightAlt, rightShift, leftControl
//             &game=missing          Reed aloud: missing (the radio isn't heard),
//                                    lost (the goose wins), late (words come late),
//                                    unplugged (the microphone goes away halfway),
//                                    woke (both tries at the first whisper wake the goose)
//   /take.html?block=recording       starting, recording, handsFree, closed, working,
//                                    pasted, copied, kept, voiceLocked,
//                                    voiceLockedHeld, failed, failedHeld,
//                                    nothingToInsert, nothingRecognized,
//                                    nothingRecognizedHeld, onlySilence,
//                                    truncated, noMicrophone, microphonePermission,
//                                    waiting, waitingCopied, waitingUnkept, sample
//             &size=tiny             how large it is: normal (default), small, tiny
//
// In the page, `__preview.emit(event, payload)` sends what the app would, as
// in `__preview.emit("take-phase", "listening")`. `__preview.asked` counts the
// commands the page has sent, and a promise in `__preview.holds` keeps the
// answer to a command back until it resolves. `__preview.with` has what the
// last one of each command came with, and `__preview.copied` is the text that
// was copied last.

import { createHash } from "node:crypto";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { createServer } from "node:http";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const ui = join(here, "../ui");
const tauri = join(here, "../src-tauri");
const port = Number(process.argv[2] ?? 8377);

// The languages, in the order and under the names the app lists them.
const languages = [...readFileSync(join(tauri, "src/l10n.rs"), "utf8").matchAll(/language!\("([a-z]+)", "([^"]+)"\)/g)].map(
  ([, code, name]) => ({ code, name }),
);
const tables = Object.fromEntries(
  readdirSync(join(tauri, "l10n"))
    .filter((name) => name.endsWith(".json") && name !== "notes.json")
    .map((name) => [name.slice(0, -5), JSON.parse(readFileSync(join(tauri, "l10n", name), "utf8"))]),
);
const speechManifest = JSON.parse(readFileSync(join(tauri, "model-manifest.json"), "utf8"));
const speakerManifest = JSON.parse(readFileSync(join(tauri, "speaker-model-manifest.json"), "utf8"));
const manifestTotalBytes =
  speechManifest.files.reduce((sum, file) => sum + file.byteCount, 0) +
  speakerManifest.files.reduce((sum, file) => sum + file.byteCount, 0);
const policy = JSON.parse(readFileSync(join(tauri, "tauri.conf.json"), "utf8")).app.security.csp;
const gameTexts = [
  process.env.RAMBLE_GAME_TEXTS,
  join(here, "../../../core/ramble-game/texts"),
  join(here, "../../../ramble-game/texts"),
  join(here, "../../../../ramble-game/texts"),
].find((dir) => dir && existsSync(join(dir, "words.json")));
const gameData = gameTexts
  ? {
      words: JSON.parse(readFileSync(join(gameTexts, "words.json"), "utf8")),
      stories: {
        en: JSON.parse(readFileSync(join(gameTexts, "stories-en.json"), "utf8")),
        ru: JSON.parse(readFileSync(join(gameTexts, "stories-ru.json"), "utf8")),
      },
      whisper: {
        en: JSON.parse(readFileSync(join(gameTexts, "whisper-en.json"), "utf8")),
        ru: JSON.parse(readFileSync(join(gameTexts, "whisper-ru.json"), "utf8")),
      },
      two: {
        "en-ru": JSON.parse(readFileSync(join(gameTexts, "two-en-ru.json"), "utf8")),
        "ru-en": JSON.parse(readFileSync(join(gameTexts, "two-ru-en.json"), "utf8")),
      },
    }
  : null;

const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".otf": "font/otf",
  ".png": "image/png",
};

// Runs in the page, before the page's own script.
function standIn(languages, tables, manifestTotalBytes, gameData) {
  const asked = new URLSearchParams(location.search);
  const system = (asked.get("system") || "en-US").split(",");
  const spoken = (tag) => {
    const primary = tag.split(/[-_.@]/)[0].toLowerCase();
    return languages.find((language) => language.code === (primary === "iw" ? "he" : primary));
  };
  let chosen = asked.get("language");
  // The keys that a Wayland desktop gave, as it calls them.
  let given = null;
  const page = () => {
    const language = languages.find((one) => one.code === chosen) ?? system.map(spoken).find(Boolean) ?? spoken("en");
    const own = system.map(spoken).filter(Boolean);
    const listed = [...new Set([...own, ...languages])];
    return {
      language: language.code,
      locale: system.find((tag) => spoken(tag) === language) ?? language.code,
      direction: language.code === "he" ? "rtl" : "ltr",
      strings: { ...tables.en, ...tables[language.code], ...(given && { "key.desktop": given }) },
      languages: listed,
    };
  };

  const heard = {};
  const emit = (event, payload) => (heard[event] ?? []).forEach((handler) => handler({ event, payload }));

  const sizes = { missing: manifestTotalBytes, ready: 0, previous: manifestTotalBytes, damaged: manifestTotalBytes };
  let model = asked.get("model") || "missing";
  // A local file or a future published model, purely for the page tests.
  const second = asked.get("second");
  let secondReady = second === "ru";
  let secondComing = false;
  const report = () => ({
    hebrewPaused: asked.has("hebrewPaused"),
    hebrewReady: asked.has("hebrewFiles"),
    hebrewHears: asked.get("hebrewFiles") === "both",
    cleanerReady: asked.has("cleaner"),
    secondEars: second ? [{
      language: second, ready: secondReady, offered: !secondReady, downloadBytes: second === "en" ? 971461408 : 0,
    }] : [],
    ready: model === "ready",
    previousReady: model === "previous",
    detail:
      model === "ready"
        ? null
        : { id: model === "previous" ? "voice.previousReady" : model === "damaged" ? "voice.damaged" : "voice.missing" },
    problem: model === "damaged",
    downloadBytes: sizes[model] ?? 0,
  });

  let terms = [
    { spoken: "century", written: "Sentry" },
    { spoken: "сентри", written: "Sentry" },
    { spoken: "אופן רמבל", written: "OpenRamble" },
  ];
  if (asked.has("terms")) terms = Array.from({ length: Number(asked.get("terms")) }, (_, at) => ({ spoken: `heard ${at}`, written: at % 10 === 4 ? `Word ${at - 1}` : `Word ${at}` }));
  const nowUnix = Math.floor(Date.now() / 1000);
  let history = [
    { id: "take-3", at: nowUnix - 120, text: "Let’s meet on Wednesday at ten, and bring the printed contract.", voiceLockSuppressed: false, flags: [{ id: "f1", offset_ms: 3200, label: "Contract", created_at_ms: 1 }] },
    { id: "take-2", at: nowUnix - 1400, text: "Поезд уходит в шесть. Встретимся у третьего вагона.", voiceLockSuppressed: false, flags: [] },
    { id: "take-1", at: nowUnix - 90_000, text: "נפגש ביום רביעי בעשר, ליד Sentry.", voiceLockSuppressed: false, flags: [] },
  ];
  if (asked.has("failed")) {
    history.unshift({ id: "take-4", at: nowUnix - 30, text: "", voiceLockSuppressed: asked.get("failed") === "locked", flags: [], hasAudio: true, held: asked.has("never") });
  }
  if (asked.has("long")) {
    history.unshift({ id: "long", at: nowUnix - 60, text: "So, the first screen: I want it calmer. One sentence that says how it works, one button, and the reeds along the bottom. And the settings, people open them once a month, so they should sit in the same window, on one page. Also check it in the dark, because most people work in the evening. And ask Maya for the new photos before Thursday.", voiceLockSuppressed: false, flags: [{ id: "f2", offset_ms: 9000, label: null, created_at_ms: 1 }] });
  }
  if (asked.has("lecture")) {
    const said = Array.from({ length: 450 }, (_, at) => `${at}. Then the office in Madrid reads the contract once more, and we meet on Wednesday at ten to sign it.`);
    history.push({ id: "lecture", at: nowUnix - 95_000, text: said.join(" "), voiceLockSuppressed: false, flags: [] });
    history.push({ id: "lecture-parts", at: nowUnix - 96_000, text: said.join("\n\n"), voiceLockSuppressed: false, flags: [] });
    history.push({ id: "silent", at: nowUnix - 97_000, text: "The sound of this one is gone.", voiceLockSuppressed: false, flags: [], hasAudio: false });
  }
  /** Nobody has said anything here yet. */
  const isNew = asked.has("empty") || (asked.has("first") && !asked.has("said"));
  if (isNew) history = [];
  // Most dictations are a sentence or two, and some are half a page.
  const long = (at) => (at % 9 === 4 ? 9 : at % 4);
  for (let at = 0; at < Number(asked.get("many")); at++) {
    const more = " The train leaves at six, and we meet at the third carriage.".repeat(long(at));
    history.push({ id: `old-${at}`, at: nowUnix - 200_000 - at * 5000, text: `${at}. Bring the printed contract, then call the office in Madrid.${more}`, voiceLockSuppressed: false, flags: [] });
  }
  /** How long it took to say a dictation. */
  const lasts = ({ text }) => Math.max(2, text.length / 14);
  const secondsOf = (id) => (id === "cafe" ? 13 : lasts(history.find((row) => row.id === id)));
  /** What a computer says that cannot do it. */
  const refused = (id, detail) => {
    if (asked.has("broken")) throw { id, with: { detail } };
  };
  let continued = null;
  // `&window=20` closes the Continue window that many seconds from now.
  const continueUntil = (row) => (asked.has("window") ? nowUnix + Number(asked.get("window")) : row.at + 45 * 60);
  let prefs = {
    coverHistory: false,
    keepDictations: asked.has("never") ? "never" : "forever",
    toneProfile: "auto",
    hebrew: asked.get("hebrew") ?? "off",
    mediaAutoPause: false,
    quieterSound: true,
    checksWordsTwice: true,
    cleansOtherVoices: false,
    windowSize: "normal",
  };

  // The dictation key: its code in the app, and what a key event calls it.
  const KEYS = { rightControl: "ControlRight", rightAlt: "AltRight", rightShift: "ShiftRight", leftControl: "ControlLeft" };
  let key = asked.get("key") in KEYS ? asked.get("key") : "rightControl";

  const waiting = (more) => ({
    kind: "waiting",
    words: "Let’s meet on Wednesday at ten, and bring the printed contract.",
    copied: false,
    job: "paste",
    keptNowhereElse: false,
    key,
    keyDown: false,
    ...more,
  });
  const blocks = {
    starting: { kind: "take", mark: "starting", elapsedMs: 0 },
    recording: { kind: "take", mark: "recording", elapsedMs: 7250 },
    handsFree: { kind: "take", mark: "handsFree", elapsedMs: 7250, key },
    sample: { kind: "sample" },
    closed: { kind: "take", mark: "closed", elapsedMs: 7250 },
    working: { kind: "take", mark: "working", elapsedMs: 7250 },
    hebrew: { kind: "hebrew", take: 8, retry: false },
    hebrewRetry: { kind: "hebrew", take: 8, retry: true },
    waitingHebrew: waiting({ hebrewTake: 9 }),
    waiting: waiting(),
    waitingLong: waiting({
      words:
        "Let’s meet on Wednesday at ten, and bring the printed contract along with the updated schedule for next quarter, the vendor notes from Tuesday’s review, and the signed appendix for the Madrid office so everyone can verify the numbers in one pass.",
    }),
    waitingCopied: waiting({ copied: true, job: "copy" }),
    waitingUnkept: waiting({ job: "copy", keptNowhereElse: true }),
  };
  // A made-up voice: syllables in words, words in sentences, and a breath between them.
  const voice = () => {
    const time = performance.now() / 1000;
    if (time % 4.2 > 3.4) return 0.1;
    const word = 0.5 + 0.5 * Math.sin(time * 5.3 + Math.sin(time * 1.7) * 2);
    return 0.14 + 0.62 * word * (0.55 + 0.45 * Math.sin(time * 23));
  };
  setInterval(() => emit("take-level", voice()), 66);
  const block = () => {
    const name = asked.get("block") || "recording";
    return { ...(blocks[name] ?? { kind: "ending", ending: name }), size: asked.get("size") || "normal" };
  };

  let atLogin = false;
  let microphone = asked.get("microphone") || "ready";
  let download;
  let justDeleted = null;
  let isOver = null;
  const microphones = [{ id: "usb", name: "USB-C Microphone" }, { id: "built-in", name: "Internal Microphone" }, { id: "headset", name: "Headset of Nora" }];
  let chosenMicrophone = asked.get("chosenMicrophone");
  const heardBy = () => {
    if (microphone === "missing") return { chosen: chosenMicrophone, missing: null, inUse: null, list: [] };
    const chosen = microphones.find(({ id }) => id === chosenMicrophone);
    return { chosen: chosenMicrophone, missing: chosenMicrophone && !chosen ? "Podcast Microphone" : null, inUse: (chosen ?? microphones[0]).name, list: microphones };
  };
  // What was understood so far of what is said now, a sentence at a time.
  const SAID = ["So, the first screen: I want it calmer.", "One sentence, the key, and nothing that blinks.", "Then everything I have said, on the left, the newest first.", "And if I look for a word, it finds the moment I said it."];
  let saying = null;
  const say = (isSaying) => {
    clearInterval(saying);
    if (!isSaying || asked.has("silent")) return;
    let at = window.__preview.saidSoFar ?? 0;
    saying = setInterval(() => {
      at = Math.min(SAID.length, at + 1);
      window.__preview.saidSoFar = at;
      emit("live-words", { words: SAID.slice(0, at).join(" ") });
    }, 700);
  };
  let voiceLock = {
    enabled: ["on", "unreadable", "learning", "gone"].includes(asked.get("voicelock")),
    modelReady: !["missing", "gone"].includes(asked.get("voicelock")),
    profileReady: ["on", "gone"].includes(asked.get("voicelock")),
    hasProfile: ["on", "unreadable", "gone"].includes(asked.get("voicelock")),
    unreadable: asked.get("voicelock") === "unreadable",
    enrolledSeconds: asked.get("voicelock") === "learning" ? 5 : 0,
    requiredSeconds: 12,
    microphoneName: "USB-C Microphone",
  };
  let teachTimer = null;
  const GAME_GUESTS = ["radio", "cafe", "neighbours", "band", "goose"];
  const gameMode = asked.get("game") || "";
  let nextGameStory = 0;
  let game = null;
  const gameLanguage = () => (page().language === "ru" ? "ru" : "en");
  const gameTwoPair = () => {
    const unique = [];
    for (const raw of system) {
      const code = String(raw ?? "").split(/[-_]/)[0].toLowerCase();
      if (code && !unique.includes(code)) unique.push(code);
    }
    if (unique.length < 2) return null;
    for (let i = 0; i < unique.length; i += 1) {
      for (let j = i + 1; j < unique.length; j += 1) {
        const key = `${unique[i]}-${unique[j]}`;
        if (gameData?.two?.[key]) return { from: unique[i], to: unique[j], key };
      }
    }
    return null;
  };
  function gameStory({ story, round = "noise" }) {
    if (!gameData) throw { id: "error.settings", with: { detail: "no game texts" } };
    const lang = gameLanguage();
    const pair = gameTwoPair();
    const rounds = pair ? ["noise", "whisper", "twoLanguages"] : ["noise", "whisper"];
    if (!rounds.includes(round)) throw { id: "error.settings", with: { detail: "round unavailable" } };
    const list = round === "noise" ? gameData.stories[lang] : round === "whisper" ? gameData.whisper[lang] : gameData.two[pair.key];
    const raw = Number(story ?? (round === "noise" ? nextGameStory : 0));
    const index = ((raw % list.length) + list.length) % list.length;
    const picked = list[index];
    return {
      round, rounds, dictationLanguages: system, index, count: list.length,
      id: picked.id, title: picked.title, titles: list.map((one) => one.title),
      pages: round === "noise" ? picked.pages : picked.pages.map((p) => p.text),
      end: picked.end ?? [], words: gameData.words[lang],
      from: picked.from, to: picked.to,
    };
  }
  function gameSwitch({ text, switchWord: wordIndex }, from, to) {
    const start = [...text.matchAll(/\S+/gu)][wordIndex].index;
    const before = text.slice(0, start);
    return { wordIndex, byteOffset: new TextEncoder().encode(before).length, charOffset: [...before].length, from, to };
  }
  const gameWordsCount = (text) => text.split(/\s+/).filter(Boolean).length;
  const gameGuestsFor = (at) => GAME_GUESTS.slice(0, Math.min(GAME_GUESTS.length, Math.floor(at / 2)));
  const gameComerFor = (at) => (at >= 2 && at % 2 === 0 ? gameGuestsFor(at).at(-1) : null);
  function stopGameTimers() {
    if (!game) return;
    clearInterval(game.timer);
    game.timer = null;
    for (const pending of game.writes) clearTimeout(pending);
    game.writes.clear();
  }
  function gameOutcome(run) {
    if (run.round === "whisper") {
      let slept = 0;
      let spokenDone = 0;
      let whisperedDone = 0;
      let whisperWordsCaught = 0;
      let spokenUnderstood = 0;
      let spokenWords = 0;
      for (const one of run.lines) {
        if (one.delivery === "spoken") {
          spokenDone += 1;
          if (Array.isArray(one.understood)) {
            spokenWords += one.understood.length;
            spokenUnderstood += one.understood.filter(Boolean).length;
          }
        } else {
          whisperedDone += 1;
          if (one.verdict === "slept") slept += 1;
          if (Array.isArray(one.understood)) whisperWordsCaught += one.understood.filter(Boolean).length;
        }
      }
      return {
        understood: spokenUnderstood,
        words: spokenWords,
        unwritten: 0,
        writing: run.writes.size,
        beaten: [],
        slept,
        totalPages: run.story.pages.length,
        spokenDone,
        whisperedDone,
        whisperWordsCaught,
        spokenUnderstood,
        spokenWords,
      };
    }
    if (run.round === "twoLanguages") {
      let understood = 0;
      let words = 0;
      let unwritten = 0;
      let writing = 0;
      let switchesFollowed = 0;
      let firstWords = 0;
      let firstUnderstood = 0;
      for (const one of run.lines) {
        if (Array.isArray(one.understood)) {
          words += one.understood.length;
          understood += one.understood.filter(Boolean).length;
          const first = one.understood.slice(0, one.switches[0].wordIndex);
          firstWords += first.length;
          firstUnderstood += first.filter(Boolean).length;
          if (one.followedSwitch) switchesFollowed += 1;
        } else if (one.failed) {
          unwritten += 1;
        } else {
          writing += 1;
        }
      }
      return {
        pagesDone: run.lines.length,
        totalPages: run.story.pages.length,
        understood,
        words,
        unwritten,
        writing,
        switchesFollowed, firstWords, firstUnderstood,
        secondWords: words - firstWords, secondUnderstood: understood - firstUnderstood,
        from: run.story.from,
        to: run.story.to,
        beaten: [],
      };
    }
    let understood = 0;
    let words = 0;
    let unwritten = 0;
    let writing = 0;
    for (const one of run.lines) {
      if (Array.isArray(one.understood)) {
        words += one.understood.length;
        understood += one.understood.filter(Boolean).length;
      } else if (one.failed) {
        unwritten += 1;
      } else {
        writing += 1;
      }
    }
    const beaten = GAME_GUESTS.filter((guest, turn) => {
      const pair = run.lines.slice((turn + 1) * 2, (turn + 2) * 2).filter((one) => one.guests.includes(guest));
      if (!pair.length) return false;
      const written = pair.filter((one) => Array.isArray(one.understood));
      if (written.length) {
        const total = written.reduce((sum, one) => sum + one.understood.length, 0);
        const right = written.reduce((sum, one) => sum + one.understood.filter(Boolean).length, 0);
        return total > 0 && right * 3 >= total * 2;
      }
      return pair.some((one) => one.verdict === "through");
    });
    return { understood, words, unwritten, writing, beaten };
  }
  function emitGame(run) {
    if (run.round === "whisper") {
      const of = run.story.pages.length * 2;
      const take = Math.min(run.take, of - 1);
      const pageIdx = Math.floor(take / 2);
      const delivery = take % 2 === 0 ? "spoken" : "whispered";
      const reedsAsleep =
        run.scene === "room" || run.scene === "over"
          ? true
          : run.scene === "done"
            ? run.verdict === "slept"
            : delivery === "whispered" && !run.woke;
      emit("voice-game", {
        round: "whisper",
        scene: run.scene,
        guest: null,
        beaten: null,
        verdict: run.verdict,
        take: run.take,
        page: pageIdx,
        pageCount: run.story.pages.length,
        of,
        delivery,
        reedsAsleep,
        guests: [],
        isNoisy: false,
        inked: run.inked,
        hint: run.hint,
        wind: run.wind,
        loud: {},
        lines: run.lines.map(({ failed, ...one }) => one),
        outcome: run.scene === "over" ? gameOutcome(run) : null,
        problem: run.problem,
      });
      return;
    }
    if (run.round === "twoLanguages") {
      const pageIdx = Math.min(run.page, run.story.pages.length - 1);
      emit("voice-game", {
        round: "twoLanguages",
        scene: run.scene,
        guest: null,
        beaten: null,
        verdict: run.verdict,
        page: run.page,
        of: run.story.pages.length,
        from: run.story.from,
        to: run.story.to,
        switchWord: run.switches[pageIdx].wordIndex,
        guests: [],
        isNoisy: false,
        inked: run.inked,
        hint: run.hint,
        wind: run.wind,
        loud: {},
        lines: run.lines.map(({ failed, ...one }) => one),
        outcome: run.scene === "over" ? gameOutcome(run) : null,
        problem: run.problem,
      });
      return;
    }
    const activeGuests = run.isAlone ? [] : gameGuestsFor(Math.min(run.page, run.story.pages.length - 1));
    const isNoisy = ["comes", "missing", "page", "done"].includes(run.scene) && activeGuests.length > 0;
    const shownGuests = run.scene === "over" ? (run.isAlone ? [] : GAME_GUESTS) : activeGuests;
    emit("voice-game", {
      round: "noise",
      scene: run.scene,
      guest: run.guest,
      beaten: run.beaten,
      verdict: run.verdict,
      page: Math.min(run.page, run.story.pages.length - 1),
      of: run.story.pages.length,
      guests: shownGuests,
      isNoisy,
      inked: run.inked,
      hint: run.hint,
      wind: run.wind,
      loud: isNoisy ? run.loud : {},
      lines: run.lines.map(({ failed, ...one }) => one),
      outcome: run.scene === "over" ? gameOutcome(run) : null,
      problem: run.problem,
    });
  }
  function finishGamePage(run, forcedVerdict = null) {
    if (run.round !== "noise" && !run.inked) {
      run.hint = "heardLittle";
      return emitGame(run);
    }
    if (run.round === "whisper") {
      if (run.woke && !run.retried) {
        Object.assign(run, { retried: true, elapsed: 0, inked: 0, woke: false, hint: "whisperHint.woke" });
        return emitGame(run);
      }
      const take = run.take;
      const pageIdx = Math.floor(take / 2);
      const delivery = take % 2 === 0 ? "spoken" : "whispered";
      const verdict = delivery === "spoken" ? "spoken" : run.woke ? "woke" : "slept";
      const height = delivery === "spoken" ? 0.85 : verdict === "slept" ? 0.92 : 0.45;
      const line = { page: pageIdx, delivery, verdict, height, guests: [], voicingRatio: delivery === "spoken" ? 0.85 : verdict === "woke" ? 0.4 : 0.03, understood: null, failed: false };
      run.lines[take] = line;
      run.scene = "done";
      run.verdict = verdict;
      run.hint = null;
      run.elapsed = 0;
      run.wind = 0;
      const count = gameWordsCount(run.story.pages[pageIdx]);
      const write = setTimeout(() => {
        run.writes.delete(write);
        if (game !== run) return;
        line.understood = Array.from({ length: count }, (_, word) => (delivery === "spoken" ? true : word < 3));
        emitGame(run);
      }, gameMode === "late" ? 2200 : 100);
      run.writes.add(write);
      emitGame(run);
      return;
    }
    if (run.round === "twoLanguages") {
      const at = run.page;
      const verdict = forcedVerdict === "lost" ? "lost" : "through";
      const line = { verdict, height: verdict === "lost" ? 0.2 : 0.88, guests: [], switches: [run.switches[at]], understood: null, followedSwitch: null, failed: false };
      run.lines[at] = line;
      run.scene = "done";
      run.verdict = verdict;
      run.hint = null;
      run.elapsed = 0;
      run.wind = 0;
      const count = gameWordsCount(run.story.pages[at]);
      const delay = gameMode === "late" ? 2200 : 120;
      const write = setTimeout(() => {
        run.writes.delete(write);
        if (game !== run) return;
        line.understood = Array.from({ length: count }, () => verdict === "through");
        line.followedSwitch = verdict === "through";
        line.height = verdict === "through" ? 0.95 : 0.2;
        emitGame(run);
      }, delay);
      run.writes.add(write);
      emitGame(run);
      return;
    }
    const at = run.page;
    const isLost = forcedVerdict ? forcedVerdict === "lost" : gameMode === "lost" && at >= 10;
    const verdict = isLost ? "lost" : "through";
    const guests = run.isAlone ? [] : gameGuestsFor(at);
    const line = { verdict, height: isLost ? 0.18 : 0.78, guests, understood: null, failed: false };
    run.lines[at] = line;
    run.scene = "done";
    run.verdict = verdict;
    run.hint = null;
    run.elapsed = 0;
    run.wind = 0;
    const count = gameWordsCount(run.story.pages[at]);
    const delay = gameMode === "late" ? 2200 : 150;
    const write = setTimeout(() => {
      run.writes.delete(write);
      if (game !== run) return;
      const understood = Array.from({ length: count }, (_, word) => (isLost ? word % 3 === 0 : !(at >= 2 && word === Math.floor(count / 2))));
      line.understood = understood;
      line.height = count ? understood.filter(Boolean).length / count : 0.5;
      emitGame(run);
    }, delay);
    run.writes.add(write);
    emitGame(run);
  }
  function finishGame(run) {
    clearInterval(run.timer);
    if (run.round === "noise") nextGameStory = (run.story.index + 1) % run.story.count;
    Object.assign(run, { timer: null, scene: "over", verdict: null, wind: 0, loud: {}, guest: null, beaten: null, hint: null });
    emitGame(run);
  }
  function startGameLoop(run) {
    clearInterval(run.timer);
    run.timer = setInterval(() => {
      if (game !== run) return clearInterval(run.timer);
      run.elapsed += 50;
      const t = run.elapsed / 1000;

      if (run.round === "whisper") {
        if (run.scene === "room") {
          run.wind = 0;
          if (run.elapsed >= 450) {
            Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null, verdict: null, woke: false });
          }
          return emitGame(run);
        }
        if (run.scene === "page") {
          const pageIdx = Math.floor(run.take / 2);
          const isWhisper = run.take % 2 === 1;
          const total = gameWordsCount(run.story.pages[pageIdx]);
          if (gameMode === "woke" && run.take === 1 && run.elapsed >= 200) {
            run.woke = true;
            run.hint = "whisperHint.woke";
          }
          run.wind = isWhisper ? (run.woke ? 0.35 : 0.04) : 0.25 + 0.5 * Math.abs(Math.sin(t * 9));
          run.inked = Math.min(Math.max(0, total - 1), Math.floor((run.elapsed / 500) * total));
          if (run.elapsed >= 500) return finishGamePage(run);
          return emitGame(run);
        }
        if (run.scene === "done") {
          run.wind = 0;
          if (run.elapsed < 250) return emitGame(run);
          run.take += 1;
          run.verdict = null;
          run.woke = false;
          run.retried = false;
          if (run.take >= run.story.pages.length * 2) return finishGame(run);
          Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null });
          return emitGame(run);
        }
        return;
      }

      if (run.round === "twoLanguages") {
        if (run.scene === "room") {
          run.wind = 0;
          if (run.elapsed >= 450) {
            Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null, verdict: null });
          }
          return emitGame(run);
        }
        if (run.scene === "page") {
          const total = gameWordsCount(run.story.pages[run.page]);
          run.wind = 0.25 + 0.5 * Math.abs(Math.sin(t * 9));
          run.inked = Math.min(Math.max(0, total - 1), Math.floor((run.elapsed / 600) * total));
          if (run.elapsed >= 600) return finishGamePage(run);
          return emitGame(run);
        }
        if (run.scene === "done") {
          run.wind = 0;
          if (run.elapsed < 300) return emitGame(run);
          run.page += 1;
          run.verdict = null;
          if (run.page >= run.story.pages.length) return finishGame(run);
          Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null });
          return emitGame(run);
        }
        return;
      }

      const active = run.isAlone ? [] : gameGuestsFor(run.page);
      run.loud = Object.fromEntries(active.map((name, idx) => [name, 0.28 + 0.52 * Math.abs(Math.sin(t * (7 + idx * 2)))]));

      if (run.scene === "room") {
        run.wind = 0;
        if (run.elapsed >= 800) {
          Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null, verdict: null, guest: null, beaten: null });
        }
        return emitGame(run);
      }
      if (run.scene === "comes") {
        run.wind = 0;
        if (gameMode === "missing" && run.guest === "radio" && !run.didMissing && run.elapsed >= 400) {
          run.didMissing = true;
          Object.assign(run, { scene: "missing", elapsed: 0, hint: null });
          return emitGame(run);
        }
        if (run.elapsed >= 700) {
          Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null, verdict: null, guest: null, beaten: null });
        }
        return emitGame(run);
      }
      if (run.scene === "missing") {
        run.wind = 0;
        if (run.elapsed >= 5000) {
          Object.assign(run, { scene: "comes", elapsed: 0, hint: null });
        }
        return emitGame(run);
      }
      if (run.scene === "page") {
        const total = gameWordsCount(run.story.pages[run.page]);
        run.wind = 0.25 + 0.55 * Math.abs(Math.sin(t * 9));
        run.inked = Math.min(Math.max(0, total - 1), Math.floor((run.elapsed / 900) * total));
        run.hint = gameMode === "lost" && run.page === 2 && run.elapsed < 450 ? "lost.radio" : null;
        if (gameMode === "unplugged" && run.page === 3 && !run.didUnplug && run.elapsed >= 400) {
          run.didUnplug = true;
          clearInterval(run.timer);
          run.timer = null;
          Object.assign(run, { scene: "paused", wind: 0, loud: {}, problem: { id: "teach.micMissing" }, hint: null });
          return emitGame(run);
        }
        if (run.elapsed >= 900) return finishGamePage(run);
        return emitGame(run);
      }
      if (run.scene === "done") {
        run.wind = 0;
        if (run.elapsed < 400) return emitGame(run);
        run.page += 1;
        run.verdict = null;
        if (run.page >= run.story.pages.length) return finishGame(run);
        const guest = run.isAlone ? null : gameComerFor(run.page);
        if (guest) {
          const prevPair = run.lines.slice(Math.max(0, run.page - 2), run.page);
          const prevBeaten = prevPair.some((one) => one.verdict === "through") ? (gameGuestsFor(run.page).at(-2) ?? "quiet") : null;
          Object.assign(run, { scene: "comes", guest, beaten: prevBeaten, elapsed: 0, hint: null });
        } else {
          Object.assign(run, { scene: "page", elapsed: 0, inked: 0, hint: null, guest: null, beaten: null });
        }
        return emitGame(run);
      }
    }, 50);
  }
  let recordedSince = 0;
  let recordedBefore = 0;
  let marks = [];
  const recordedFor = () => recordedBefore + (meetingRec.state === "recording" ? (Date.now() - recordedSince) / 1000 : 0);
  let meetingRec = { state: "idle", activeId: null, elapsedSeconds: 0, systemAudioActive: false, transcribingCount: 0 };
  let mine = { devices: [], adding: false, nearby: [], asking: null, problem: null };
  const step = (next) => {
    mine = { ...mine, ...next };
    emit("devices-changed", null);
  };
  {
    const met = Date.now() - 12 * 60_000;
    const near = [{ id: "near", name: "Pixel 9", kind: "android" }];
    const asking = { name: "Pixel 9", digits: "482913", waits: asked.get("devices") === "waiting" };
    if (asked.get("devices") === "known") {
      mine.devices = [
        { id: "mac", name: "MacBook Pro", kind: "mac", met },
        { id: "pixel", name: "Pixel 9", kind: "android", met: met - 86_400_000 },
      ];
    } else if (asked.get("devices") === "adding") mine = { ...mine, adding: true, nearby: near };
    else if (["lost", "noNetwork", "needsUpdate"].includes(asked.get("devices"))) mine.problem = asked.get("devices");
    else if (asked.has("devices")) mine = { ...mine, adding: true, nearby: near, asking };
  }
  let playing = null;
  let stopped = null;
  let meetings = isNew
    ? []
    : [
        {
          id: "6F9619FF-8B86-4011-B42D-00C04FC964FF",
          title: null,
          startedAt: "2026-12-10T17:30:00Z",
          startedAtUnix: 1796923800,
          duration: 184,
          transcriptionState: asked.get("recording") || "complete",
          endReason: asked.get("ended") || "stoppedByUser",
          isMeeting: true,
          ...(asked.has("moments") && { flags: [{ id: "m1", offset_ms: 6000, label: "Release" }, { id: "m2", offset_ms: 14_000 }, { id: "m3", offset_ms: 120_000 }] }),
          ...(["live", "failed", "waitingForModel"].includes(asked.get("recording")) && { wordless: true }),
          utterances: [
            { id: "11111111-2222-4333-8444-555555555555", channel: "microphone", start: 4, end: 11, text: "Let’s ship offline meetings for Windows and Linux today.", isFailed: false },
            { id: "66666666-7777-4888-8999-AAAAAAAAAAAA", channel: "system", start: 12, end: 21, text: "Sounds great, both tracks stay local on disk.", isFailed: false },
          ],
        },
      ];
  /** Two people who talk by turns for `seconds`, 150 words a minute. */
  const talk = (seconds) =>
    Array.from({ length: seconds / 8 }, (_, at) => ({
      id: `line-${at}`,
      channel: at % 3 ? "system" : "microphone",
      start: at * 8,
      end: at * 8 + 7.5,
      text: `${at}. Then the office in Madrid reads the contract once more, and we meet on Wednesday at ten to sign it.`,
      isFailed: false,
    }));
  const recorded = (id, startedAtUnix, duration) => ({ ...meetings[0], id, startedAtUnix, duration, title: null, transcriptionState: "complete", utterances: talk(duration) });
  if (asked.has("hour")) meetings.unshift(recorded("hour", nowUnix - 4000, 3600 * (Number(asked.get("hour")) || 1)));
  for (let at = 0; at < Number(asked.get("recordings")); at++) meetings.push(recorded(`recording-${at}`, nowUnix - 300_000 - at * 90_000, 600));
  const answers = {
    l10n: page,
    set_language: ({ code }) => {
      if (!languages.some((language) => language.code === code)) throw { id: "error.language", with: { detail: `no language "${code}"` } };
      chosen = code;
      emit("language", page());
    },
    dictation_hotkey: () => (asked.has("nokey") ? null : !asked.has("portal") ? { id: key, code: KEYS[key] } : given && { id: "desktop", code: "" }),
    ask_desktop: ({ otherKeys }) => {
      given = otherKeys ? "Pause" : "Ctrl+Super+Space";
      window.__preview.notices = window.__preview.notices.filter((one) => one !== "notice.askKeys");
      emit("language", page());
      emit("hotkey-changed", answers.dictation_hotkey());
      emit("notices-changed");
    },
    set_dictation_hotkey: ({ key: next }) => {
      if (!(next in KEYS)) throw { id: "error.hotkey", with: { detail: `unknown key "${next}"` } };
      key = next;
      const updated = { id: key, code: KEYS[key] };
      emit("hotkey-changed", updated);
      return updated;
    },
    start_at_login: () => atLogin,
    set_start_at_login: ({ enabled }) => {
      if (asked.has("refuse")) throw { id: "error.startAtLogin", with: { detail: "Access is denied. (os error 5)" } };
      atLogin = enabled;
    },
    voice_lock_status: () => voiceLock,
    set_voice_lock_enabled: ({ enabled }) => {
      voiceLock = { ...voiceLock, enabled };
      return voiceLock;
    },
    reset_voice_lock: () => {
      voiceLock = { ...voiceLock, enabled: false, profileReady: false, hasProfile: false, unreadable: false, enrolledSeconds: 0 };
      return voiceLock;
    },
    start_voice_lock_teaching: () => {
      clearInterval(teachTimer);
      if (microphone !== "ready") throw { id: microphone === "off" ? "teach.micDenied" : "teach.micMissing" };
      const wrong = ["tooQuiet", "tooNoisy", "anotherVoice", "silence"].find((one) => one === asked.get("teach")) ?? null;
      // A voice that is there stays until the new one is whole.
      const replaces = voiceLock.profileReady || voiceLock.unreadable;
      let enrolledSeconds = voiceLock.enrolledSeconds;
      let tick = 0;
      teachTimer = setInterval(() => {
        tick++;
        const level = wrong === "silence" ? 0.02 : 0.25 + 0.55 * Math.abs(Math.sin(tick * 0.45));
        const accepted = !wrong && tick % 25 === 0;
        if (accepted) enrolledSeconds = Math.min(12, enrolledSeconds + 4);
        const fails = accepted && asked.get("teach") === "fails";
        const done = !fails && enrolledSeconds >= 12;
        if (done) voiceLock = { ...voiceLock, enabled: true, profileReady: true, hasProfile: true, unreadable: false, enrolledSeconds: 0 };
        else if (accepted && !fails && !replaces) voiceLock = { ...voiceLock, hasProfile: true, enrolledSeconds };
        if (done || fails) clearInterval(teachTimer);
        emit("voice-lock-teaching", {
          level,
          enrolledSeconds,
          requiredSeconds: 12,
          accepted,
          rejection: tick % 25 === 0 ? wrong : null,
          problem: fails ? { id: "error.voiceLock", with: { detail: "There is not enough space on the disk. (os error 112)" } } : null,
          done,
          status: accepted ? voiceLock : null,
        });
      }, 60);
      return voiceLock;
    },
    // What Ramble writes in the café, a moment after the lesson.
    lesson_in_a_cafe: () =>
      asked.get("cafe") === "none"
        ? null
        : new Promise((write) =>
            setTimeout(
              () =>
                write({
                  withVoice: "This is my voice on an ordinary day, at an ordinary pace. When someone else speaks, leave their words where they are.",
                  without: asked.get("cafe") === "nothing" ? "" : "There was nothing so very remarkable. This is my voice on an ordinary day, at an ordinary pace. When someone else speaks, leave their words where they are, when she thought it over afterwards.",
                  seconds: 13,
                }),
              500,
            ),
          ),
    forget_lesson: () => {},
    stop_voice_lock_teaching: () => {
      clearInterval(teachTimer);
      teachTimer = null;
    },
    voice_game_story: gameStory,
    start_voice_game: (args) => {
      const story = gameStory(args);
      if (game && game.scene !== "over") return;
      if (microphone !== "ready") throw { id: microphone === "off" ? "teach.micDenied" : "teach.micMissing" };
      stopGameTimers();
      const bilingual = gameData.two[`${story.from}-${story.to}`]?.[story.index];
      game = {
        round: story.round,
        story,
        switches: bilingual?.pages.map((p) => gameSwitch(p, story.from, story.to)),
        take: 0,
        woke: false,
        retried: false,
        scene: "room",
        guest: null,
        beaten: null,
        verdict: null,
        page: 0,
        inked: 0,
        hint: null,
        wind: 0,
        loud: {},
        lines: [],
        problem: null,
        isAlone: false,
        didMissing: false,
        didUnplug: false,
        elapsed: 0,
        timer: null,
        writes: new Set(),
      };
      emitGame(game);
      startGameLoop(game);
    },
    voice_game_says: ({ what }) => {
      if (!game) return;
      if (what === "again" && game.scene === "page") {
        Object.assign(game, { elapsed: 0, inked: 0, hint: null, woke: false });
        emitGame(game);
      } else if (what === "next" && game.scene === "page") {
        finishGamePage(game, game.inked > 0 ? "through" : "lost");
      } else if (what === "alone" && game.round === "noise" && game.scene === "missing") {
        Object.assign(game, { isAlone: true, scene: "page", elapsed: 0, inked: 0, guest: null, hint: null, loud: {} });
        emitGame(game);
      } else if (what === "halt" && ["room", "comes", "missing", "page", "done"].includes(game.scene)) {
        clearInterval(game.timer);
        game.timer = null;
        Object.assign(game, { pausedFrom: game.scene, scene: "paused", wind: 0, loud: {}, hint: null });
        emitGame(game);
      } else if (what === "resume" && game.scene === "paused") {
        if (microphone !== "ready") throw { id: microphone === "off" ? "teach.micDenied" : "teach.micMissing" };
        const whisper = game.round === "whisper";
        const at = whisper ? "take" : "page";
        if (game.pausedFrom === "done") game[at] += 1;
        if (game[at] >= game.story.pages.length * (whisper ? 2 : 1)) return finishGame(game);
        const nextScene = game[at] === 0 ? "room" : "page";
        Object.assign(game, { scene: nextScene, pausedFrom: null, elapsed: 0, inked: 0, problem: null,
          hint: null, verdict: null, woke: false, retried: false });
        emitGame(game);
        startGameLoop(game);
      }
    },
    voice_game_over_the_goose: () => {
      if (!game || game.round !== "noise" || game.isAlone) return null;
      const best = game.story.pages[10] ?? game.story.pages.at(-1) ?? "";
      const without = gameMode === "lost" ? "" : `${best.split(/\s+/).slice(0, 3).join(" ")}.`;
      return { withVoice: best, without };
    },
    leave_voice_game: () => {
      stopGameTimers();
      game = null;
    },
    meeting_status: () => ({ ...meetingRec, elapsedSeconds: recordedFor() }),
    start_meeting: () => {
      refused("error.meeting", "Access is denied. (os error 5)");
      meetingRec = { state: "recording", activeId: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE", elapsedSeconds: 0, systemAudioActive: !asked.has("deaf"), transcribingCount: 0 };
      [recordedSince, recordedBefore, marks] = [Date.now(), 0, []];
      say(true);
      emit("meetings-changed", null);
      return meetingRec;
    },
    pause_meeting: () => {
      recordedBefore = recordedFor();
      meetingRec = { ...meetingRec, state: "paused" };
      say(false);
      emit("meetings-changed", null);
      return answers.meeting_status();
    },
    resume_meeting: () => {
      recordedSince = Date.now();
      meetingRec = { ...meetingRec, state: "recording" };
      say(true);
      emit("meetings-changed", null);
      return answers.meeting_status();
    },
    flag_meeting: () => {
      const offsetMs = Math.round(recordedFor() * 1000);
      marks = [...marks, { id: `mark-${marks.length}`, offset_ms: offsetMs, label: null }];
      return { offsetMs };
    },
    meeting_level: voice,
    stop_meeting: () => {
      const id = meetingRec.activeId || "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE";
      const duration = Math.max(14, recordedFor());
      meetingRec = { state: "idle", activeId: null, elapsedSeconds: 0, systemAudioActive: false, transcribingCount: 0 };
      say(false);
      window.__preview.saidSoFar = 0;
      const created = {
        id,
        title: null,
        startedAt: new Date().toISOString().replace(/\.\d+Z$/, "Z"),
        startedAtUnix: Math.floor(Date.now() / 1000),
        duration,
        transcriptionState: "complete",
        endReason: "stoppedByUser",
        isMeeting: true,
        flags: marks,
        utterances: [{ id: "99999999-8888-4777-8666-555555555555", channel: "microphone", start: 0, end: 4, text: "Quick local test recording.", isFailed: false }],
      };
      meetings = [created, ...meetings];
      emit("meetings-changed", null);
      return created;
    },
    list_meetings: () =>
      meetings.map(({ utterances, wordless, flags, ...row }) => ({
        ...row,
        utteranceCount: wordless ? 0 : utterances.length,
        preview: wordless ? "" : utterances[0].text,
      })),
    transcribe_meeting: ({ id }) => {
      const row = meetings.find((one) => one.id === id);
      row.transcriptionState = "live";
      setTimeout(() => {
        Object.assign(row, { transcriptionState: "complete", wordless: false });
        emit("meetings-changed", null);
      }, 2500);
    },
    get_meeting_transcript: ({ id }) => {
      const row = meetings.find((one) => one.id === id);
      const m = row?.wordless ? { ...row, utterances: [] } : row;
      if (!m) throw { id: "error.meeting", with: { detail: "Recording not found." } };
      return { ...m, systemAudio: { wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: !asked.has("onesided") }, gaps: [], plainText: "", flags: row.flags ?? [] };
    },
    recording_loudness: () => Array.from({ length: 160 }, (_, at) => (at < 8 || at > 150 ? 0 : 20 + Math.round(60 * Math.abs(Math.sin(at * 0.7) * Math.cos(at * 0.13))))),
    // Words with a breath between them, as loud as chance has it.
    voice_of: ({ id }) => {
      const seconds = secondsOf(id);
      const count = Math.round(Math.min(100, Math.max(12, 16 * Math.sqrt(seconds))));
      let state = [...id].reduce((sum, letter) => sum * 31 + letter.charCodeAt(0), 7) % 2147483647;
      const chance = () => (state = (state * 48271) % 2147483647) / 2147483647;
      let left = 0;
      let loud = 0;
      const wind = Array.from({ length: count }, () => {
        if (left-- <= 0) [left, loud] = chance() < 0.25 ? [Math.floor(chance() * 4), 110] : [2 + Math.floor(chance() * 7), 34 + chance() * 24];
        return Math.round(loud + chance() * 14);
      });
      return { seconds, wind };
    },
    save_picture: (png) => {
      refused("error.picture", "There is not enough space on the disk. (os error 112)");
      window.__preview.picture = png;
    },
    play_recording: ({ id, from }) => {
      refused("error.play", "no speakers");
      clearInterval(playing);
      let at = from;
      const duration = meetings.find((one) => one.id === id)?.duration ?? secondsOf(id);
      const tell = (more) => {
        window.__preview.sounds = more?.playing ?? true;
        emit("recording-plays", { id, at, level: 0.4 + 0.3 * Math.sin(at * 9), playing: true, ended: false, ...more });
      };
      playing = setInterval(() => {
        at = Math.min(duration, at + 0.05);
        if (at < duration) return tell();
        clearInterval(playing);
        tell({ playing: false, ended: true });
      }, 50);
      stopped = () => tell({ playing: false });
    },
    play_dictation: ({ id, from, share }) => {
      window.__preview.played = { id, from, share };
      return answers.play_recording({ id, from: share === null ? from : Math.max(0, share * secondsOf(id) - 1) });
    },
    is_ordinary_word: ({ word }) => word.length <= 4 || ["meet", "wednesday", "bring", "contract", "встретимся"].includes(word.toLowerCase()),
    fix_word: ({ id, index, written, always }) => {
      refused("error.meeting", "Access is denied. (os error 5)");
      const row = history.find((one) => one.id === id);
      let at = -1;
      row.text = row.text.replace(/\S+/g, (token) => {
        at += 1;
        if (at !== index) return token;
        const [, before, heard, after] = token.match(/^([^\p{L}\p{N}]*)(.*?)([^\p{L}\p{N}]*)$/su);
        if (always) terms = [...terms.filter((one) => one.spoken !== heard), { spoken: heard, written }];
        return before + written + after;
      });
    },
    delete_said: ({ ids }) => {
      refused("error.delete", "Access is denied. (os error 5)");
      const isGone = ({ id }) => ids.includes(id);
      justDeleted = { ids, history, meetings };
      history = history.filter((row) => !isGone(row));
      meetings = meetings.filter((row) => !isGone(row));
      emit("history-changed", null);
      emit("meetings-changed", null);
      emit("just-deleted", ids.length);
      clearTimeout(isOver);
      isOver = setTimeout(() => {
        justDeleted = null;
        emit("just-deleted", 0);
      }, 10_000);
    },
    undo_delete: () => {
      if (!justDeleted) return [];
      clearTimeout(isOver);
      const { ids, ...before } = justDeleted;
      ({ history, meetings } = before);
      justDeleted = null;
      emit("just-deleted", 0);
      emit("history-changed", null);
      emit("meetings-changed", null);
      return ids;
    },
    rename_meeting: ({ id, title }) => {
      refused("error.meeting", "Access is denied. (os error 5)");
      meetings = meetings.map((row) => (row.id === id ? { ...row, title } : row));
      emit("meetings-changed", null);
    },
    microphones: () => heardBy(),
    set_microphone: ({ id }) => {
      refused("error.settings", "Access is denied. (os error 5)");
      chosenMicrophone = id;
      return heardBy();
    },
    set_appearance: () => {},
    pause_recording: () => {
      clearInterval(playing);
      stopped?.();
    },
    make_recording_page: () => new Promise((done) => setTimeout(done, 600)),
    delete_meeting: ({ id }) => {
      refused("error.meeting", "Access is denied. (os error 5)");
      meetings = meetings.filter((row) => row.id !== id);
      emit("meetings-changed", null);
    },
    meetings_folder: () => (asked.get("platform") === "win11" || asked.get("platform") === "win10"
      ? "C:\\Users\\mik\\AppData\\Roaming\\OpenRamble\\Recordings"
      : "~/.local/share/OpenRamble/Recordings"),
    open_meetings_folder: () => {},
    app_version: () => "0.56.1",
    quit: () => (window.__preview.quit = true),
    open_new_versions: () => refused("error.website", "no browser"),
    session_notices: () => [...window.__preview.notices],
    put_notice_away: ({ notice }) => void (window.__preview.notices = window.__preview.notices.filter((one) => one !== notice)),
    microphone: () => microphone,
    microphone_name: () => "USB-C Microphone",
    preferences: () => ({ ...prefs }),
    set_cover_history: ({ enabled }) => {
      prefs = { ...prefs, coverHistory: Boolean(enabled) };
      return { ...prefs };
    },
    set_keep_dictations: ({ retention }) => {
      prefs = { ...prefs, keepDictations: retention };
      if (retention === "never") {
        refused("error.delete", "Access is denied. (os error 5)");
        history = [];
        emit("take-phase", "idle");
      }
      return { ...prefs };
    },
    platform_surface: () => {
      const forced = asked.get("platform");
      const os = forced === "win11" || forced === "win10" ? "windows" : (forced === "macos" ? "macos" : "linux");
      return {
        os,
        win11: forced === "win11",
        transparencyEnabled: forced === "win11" && asked.get("solid") !== "1",
        solidSurfaces: Boolean(prefs.solidSurfaces),
        canPauseMedia: os === "linux" && !asked.has("noplayerctl"),
        canTurnDownSound: os !== "macos",
        tray: !asked.has("notray"),
      };
    },
    set_solid_surfaces: ({ enabled }) => {
      prefs = { ...prefs, solidSurfaces: Boolean(enabled) };
      return { ...prefs };
    },
    // Turning the switch on in Settings, which the page notices on coming back.
    open_microphone_settings: () => void (microphone = "ready"),
    model_report: report,
    install_model: () => {
      const total = manifestTotalBytes;
      let received = 0;
      download = setInterval(() => {
        // A network that goes quiet: past the middle, no more bytes arrive.
        if (asked.has("stall") && received > total / 2) return;
        received = Math.min(total, received + Math.ceil(total / 30));
        emit("model-progress", { received, total });
        if (asked.has("broken") && received > total / 3) {
          clearInterval(download);
          return emit("model-finished", { id: "download.unsaved", with: { detail: "There is not enough space on the disk. (os error 112)" } });
        }
        if (received < total) return;
        clearInterval(download);
        model = "ready";
        emit("model-finished", null);
      }, 120);
    },
    install_second_model: ({ language }) => {
      if (language !== "en" || second !== "en") throw new Error("no published model");
      secondComing = true;
      emit("second-ear-progress", { received: 1048576, total: 971461408 });
      if (asked.has("stall")) return;
      download = setTimeout(() => {
        secondReady = true;
        secondComing = false;
        emit("second-ear-finished", null);
      }, 500);
    },
    install_speaker_model: () => {
      setTimeout(() => {
        if (asked.has("broken")) emit("voice-lock-problem", { id: "download.unsaved", with: { detail: "There is not enough space on the disk. (os error 112)" } });
        else voiceLock = { ...voiceLock, modelReady: true };
        emit("voice-lock-changed", voiceLock);
      }, 600);
    },
    cancel_install: () => {
      clearInterval(download);
      if (secondComing) {
        secondComing = false;
        return emit("second-ear-finished", null);
      }
      emit("model-finished", null);
    },
    dictionary: () => terms.map((row) => ({ ...row })),
    add_word: ({ spoken, written }) => {
      refused("error.dictionary", "There is not enough space on the disk. (os error 112)");
      const known = terms.find((row) => row.spoken.toLowerCase() === spoken.toLowerCase());
      if (known) known.written = written;
      else terms.push({ spoken, written });
    },
    remove_word: ({ spoken }) => {
      refused("error.dictionary", "There is not enough space on the disk. (os error 112)");
      terms = terms.filter((row) => row.spoken !== spoken);
    },
    devices: () => mine,
    set_adding_device: ({ adding }) => step({ adding, nearby: adding ? [{ id: "near", name: "Pixel 9", kind: "android" }] : [], problem: null }),
    add_device: () => step({ asking: { name: "Pixel 9", digits: "482913", waits: false } }),
    compare_device: ({ same }) =>
      step(
        same
          ? { asking: null, adding: false, nearby: [], devices: [...mine.devices, { id: "pixel", name: "Pixel 9", kind: "android", met: Date.now() }] }
          : { asking: null, problem: "differed" },
      ),
    forget_device: ({ id }) => step({ devices: mine.devices.filter((one) => one.id !== id) }),
    library_record: ({ action, continuing: id }) => {
      const kept = prefs.keepDictations !== "never";
      const nothingToInsert = action === "finish" && asked.has("emptied");
      const words = action === "finish" && !kept && !nothingToInsert;
      if (action === "start") continued = id;
      const longer = history.find((row) => row.id === (id ?? continued));
      if (action === "start") refused("error.meeting", "no microphone");
      say(action === "start");
      if (action === "finish" || action === "discard") window.__preview.saidSoFar = 0;
      if (action === "finish" && kept && !nothingToInsert) {
        const said = "Let’s meet on Wednesday at ten.";
        if (longer) history = [{ ...longer, text: `${longer.text}\n\n${said}` }, ...history.filter((row) => row !== longer)];
        else history = [{ id: `take-${Date.now()}`, at: Date.now() / 1000, text: said, voiceLockSuppressed: asked.has("othervoice"), flags: [] }, ...history];
      }
      return {
        unkept: words ? "Let’s meet on Wednesday at ten." : null,
        voiceLocked: action === "finish" && !nothingToInsert && asked.has("othervoice"),
        keptApart: action === "finish" && Boolean(id ?? continued) && !longer,
        nothingToInsert,
        nothingRecognized: false,
      };
    },
    library_level: voice,
    dictation_history: () => history.map((row) => ({ hasAudio: true, seconds: row.hasAudio === false ? null : lasts(row), ...row, continueUntil: continueUntil(row) })),
    // `&failed=again` still hears nothing.
    retry_dictation: async ({ id }) => {
      await new Promise((done) => setTimeout(done, 300));
      if (asked.get("failed") === "again") throw { id: "history.stillNothing" };
      history = history.map((row) => (row.id === id ? { ...row, text: "Let’s move the call to Thursday.", voiceLockSuppressed: false } : row));
    },
    copy_history_text: ({ text }) => {
      refused("error.copy", "the clipboard is in use by another application");
      window.__preview.copied = text;
    },
    delete_history_entry: ({ id }) => {
      refused("error.delete", "Access is denied. (os error 5)");
      history = history.filter((row) => row.id !== id);
    },
    clear_history: () => {
      refused("error.delete", "Access is denied. (os error 5)");
      history = [];
    },
    take_block: block,
    take_block_fits: (size) => void (window.__preview.fits = size),
    take_block_act: () => emit("take-block", { kind: "ending", ending: "pasted", size: "normal" }),
    take_block_copy: ({ words }) => {
      refused("error.copy", "the clipboard is in use by another application");
      window.__preview.copied = words;
      return true;
    },
    take_block_later: () => emit("take-block", { kind: "hidden", size: "normal" }),
    set_hebrew: ({ mode }) => {
      prefs = { ...prefs, hebrew: mode };
      return { ...prefs };
    },
    hebrew_action: (args) => {
      window.__preview.hebrewAction = args;
      emit("take-block", args.dismiss ? { kind: "hidden" } : blocks.waitingUnkept);
    },
    set_tone_profile: ({ profile }) => {
      prefs = { ...prefs, toneProfile: profile };
      return { ...prefs };
    },
    set_window_size: ({ size }) => {
      prefs = { ...prefs, windowSize: size };
      return { ...prefs };
    },
    set_media_auto_pause: ({ enabled }) => {
      prefs = { ...prefs, mediaAutoPause: Boolean(enabled) };
      return { ...prefs };
    },
    set_checks_words_twice: ({ enabled }) => {
      prefs = { ...prefs, checksWordsTwice: Boolean(enabled) };
      return { ...prefs };
    },
    set_cleans_other_voices: ({ enabled }) => {
      prefs = { ...prefs, cleansOtherVoices: Boolean(enabled) };
      return { ...prefs };
    },
    set_quieter_sound: ({ enabled }) => {
      prefs = { ...prefs, quieterSound: Boolean(enabled) };
      return { ...prefs };
    },
    search_everything: ({ query }) => {
      const asked = query.toLowerCase().split(/\s+/).filter(Boolean);
      const all = [
        ...history.map((row) => ({ id: row.id, snippet: row.text, startMs: null, text: row.text })),
        ...meetings.map((row) => {
          const said = row.utterances.find((one) => asked.some((word) => one.text.toLowerCase().includes(word))) ?? row.utterances[0];
          return { id: row.id, snippet: said.text, startMs: said.start * 1000, text: row.utterances.map((one) => one.text).join(" ") };
        }),
      ];
      const matches = (text) =>
        asked
          .map((word) => [text.toLowerCase().indexOf(word), word.length])
          .filter(([from]) => from >= 0)
          .map(([from, length]) => [from, from + length])
          .sort(([one], [two]) => one - two);
      const holds = (one, how) => asked[how]((word) => one.text.toLowerCase().includes(word));
      const hit = ({ text, ...rest }) => ({ ...rest, matches: matches(rest.snippet) });
      return {
        exact: all.filter((one) => holds(one, "every")).map(hit),
        related: all.filter((one) => !holds(one, "every") && holds(one, "some")).map(hit),
      };
    },
    numbers: () => {
      const day = (ago) => {
        const date = new Date(Date.now() - ago * 86_400_000);
        return date.getFullYear() * 10000 + (date.getMonth() + 1) * 100 + date.getDate();
      };
      // Before the first word: the ground is bare.
      if ((asked.has("first") && !asked.has("said")) || asked.get("numbers") === "none") return { words: 0, wordsPerMinute: 0, minutesSaved: 0, daysInARow: 0, today: day(0), days: Array(28).fill(0), year: [{ day: day(0), words: 0, takes: 0 }] };
      // A made-up autumn: quiet weekends, a few loud weeks, five days in a row.
      const days = Array.from({ length: 84 }, (_, at) => {
        const weekday = new Date(Date.now() - (83 - at) * 86_400_000).getDay();
        const wave = Math.sin(at * 0.9) + Math.sin(at * 2.3 + 1) + Math.sin(at / 9) * 1.4;
        if (at === 78 || (wave < -0.6 && at < 79)) return 0;
        return Math.round((weekday % 6 === 0 ? 260 : 1100) * (1.2 + wave * 0.42) + 40);
      });
      const words = asked.get("numbers") === "few" ? 34 : days.reduce((sum, one) => sum + one, 0);
      const shown = asked.get("numbers") === "few" ? [...Array(27).fill(0), 34] : days;
      // The picture of a year begins with the first of a month, eleven months ago.
      const first = new Date(new Date().getFullYear(), new Date().getMonth() - (asked.get("numbers") === "few" ? 0 : 11), 1, 12);
      const year = Array.from({ length: Math.round((new Date().setHours(12) - first) / 86_400_000) + 1 }, (_, at, whole = Math.round((new Date().setHours(12) - first) / 86_400_000)) => {
        const words = shown.at(at - whole - 1) ?? days[(at * 5) % 84];
        return { day: day(whole - at), words, takes: words && Math.ceil(words / (60 + 45 * Math.sin(at * 1.7))) };
      });
      return { words, wordsPerMinute: 148.4, minutesSaved: words / 53 - words / 148.4, daysInARow: 5, today: day(0), days: shown, year };
    },
    add_moment_flag: ({ entryId, offsetMs, label }) => {
      const flag = { id: `flag-${Date.now()}`, offset_ms: offsetMs || 0, label: label || null, created_at_ms: Date.now() };
      const row = history.find((h) => h.id === entryId);
      if (row) row.flags = [...(row.flags || []), flag];
      return flag;
    },
    get_moment_flags: ({ entryId }) => (history.find((h) => h.id === entryId)?.flags || []),
    shape_ramble: ({ text, recipe }) =>
      recipe === "action_items"
        ? text.split(/(?<=\.)\s+/).map((one) => `- [ ] ${one}`).join("\n")
        : recipe === "bullets"
          ? text.split(/(?<=\.)\s+/).map((one) => `- ${one}`).join("\n")
          : text,
  };

  try {
    if (asked.has("first")) localStorage.removeItem("openramble.onboardingDone");
    else localStorage.setItem("openramble.onboardingDone", "1");
    if (asked.has("started")) localStorage.setItem("openramble.onboardingStarted", "1");
    else localStorage.removeItem("openramble.onboardingStarted");
    if (asked.get("step")) localStorage.setItem("openramble.onboardingStep", asked.get("step"));
    else localStorage.removeItem("openramble.onboardingStep");
  } catch {}

  window.__preview = {
    emit,
    asked: {},
    with: {},
    holds: {},
    fits: null,
    notices: [...(asked.has("nokey") ? ["notice.noKey"] : []), ...(asked.has("portal") ? ["notice.askKeys"] : []), ...(asked.get("notices") || "").split(",").filter(Boolean)],
  };
  window.__TAURI__ = {
    core: {
      invoke: async (command, values = {}) => {
        if (!(command in answers)) throw new Error(`the stand-in has no answer for ${command}`);
        window.__preview.asked[command] = (window.__preview.asked[command] ?? 0) + 1;
        window.__preview.with[command] = values;
        await window.__preview.holds[command];
        // The app answers in JSON: what comes back is always a new object.
        return JSON.parse(JSON.stringify((await answers[command](values)) ?? null));
      },
    },
    event: {
      listen: async (event, handler) => {
        (heard[event] ??= []).push(handler);
        return () => (heard[event] = heard[event].filter((one) => one !== handler));
      },
    },
  };
}

const script = `(${standIn})(${JSON.stringify(languages)}, ${JSON.stringify(tables)}, ${manifestTotalBytes}, ${JSON.stringify(gameData)});\n`;

// The policy as the app completes it: every script and style sheet written
// into a page is let in by name (here by its hash), and nothing else that is
// inline may run or apply.
function policyFor(html) {
  const hashes = (tag) =>
    [...html.matchAll(new RegExp(`<${tag}(?![^>]*\\ssrc=)[^>]*>([\\s\\S]*?)</${tag}>`, "g"))]
      .filter(([, body]) => body.trim())
      .map(([, body]) => `'sha256-${createHash("sha256").update(body.replaceAll("\r\n", "\n")).digest("base64")}'`)
      .join(" ");
  const directives = policy.split(";").map((directive) => directive.trim());
  const styles = directives.findIndex((directive) => directive.startsWith("style-src"));
  directives[styles] += ` ${hashes("style")}`;
  directives.push(`script-src 'self' ${hashes("script")}`);
  return directives.join("; ");
}

createServer((request, response) => {
  const path = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
  if (path === "/__preview.js") {
    response.writeHead(200, { "content-type": TYPES[".js"], "cache-control": "no-store" });
    response.end(script);
    return;
  }
  // A browser asks for this by itself; the app's own window never does.
  if (path === "/favicon.ico") {
    response.writeHead(204).end();
    return;
  }
  const file = join(ui, normalize(path === "/" ? "/index.html" : path));
  if (!file.startsWith(ui)) {
    response.writeHead(403).end();
    return;
  }
  let body;
  try {
    body = readFileSync(file);
  } catch {
    response.writeHead(404).end();
    return;
  }
  const headers = { "content-type": TYPES[extname(file)] ?? "application/octet-stream", "cache-control": "no-store" };
  if (extname(file) === ".html") {
    const html = body.toString("utf8");
    headers["content-security-policy"] = policyFor(html);
    body = html.replace("</head>", '  <script src="/__preview.js"></script>\n  </head>');
  }
  response.writeHead(200, headers);
  response.end(body);
}).listen(port, "127.0.0.1", function () { console.log(`http://localhost:${this.address().port}/index.html`); });
