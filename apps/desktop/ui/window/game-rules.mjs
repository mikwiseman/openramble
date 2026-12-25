// What the game page shows for every event from the app: words, face, buttons,
// stage and what is said to a screen reader. Plain values and no page.

/** The namespace of SVG elements. */
export const SVG = "http://www.w3.org/2000/svg";
/** Who makes noise, in the order in which they join in. */
export const GUESTS = ["radio", "cafe", "neighbours", "band", "goose"];
/** The parts of the small face in folk.js. */
export const FACES = ["talks", "smiles", "sighs", "hushes"];
/** Seconds to wait at the end while a page is still being written. */
export const COUNTING_WAIT = 10;

const SUPPORTED_LANGUAGES = new Set(["en", "ru"]);
const hasWords = (text) => Boolean(text && /[\p{L}\p{N}]/u.test(text));
const sameProblem = (one, two) => JSON.stringify(one ?? null) === JSON.stringify(two ?? null);

/**
 * Whether either door to the game is shown: the voice is known, both models are
 * ready, and the app speaks English or Russian.
 */
export function mayPlay({ voiceLock, model, language } = {}) {
  return Boolean(
    voiceLock?.profileReady &&
    !voiceLock?.unreadable &&
    voiceLock?.modelReady &&
    (model?.ready || model?.previousReady) &&
    SUPPORTED_LANGUAGES.has(language),
  );
}

/** Whether every guest was out-read. */
export function isAllBeaten(beaten = []) {
  const list = Array.isArray(beaten) ? beaten : [];
  return GUESTS.every((guest) => list.includes(guest));
}

/** The heading at the end: all five beaten, all but the goose, or anything else. */
export function endHeading(beaten = []) {
  const list = Array.isArray(beaten) ? beaten : [];
  if (isAllBeaten(list)) return "endAll";
  if (GUESTS.slice(0, -1).every((guest) => list.includes(guest)) && !list.includes("goose")) return "endGoose";
  return "endSome";
}

/** The label of the story chooser, taken from `words.story` without its placeholder. */
export const storyLabel = (template = "") => template.replace(/\s*\{word\}\s*/g, "").replace(/[:：]\s*$/, "").trim();

/** Cuts a template at `{name}` so a placeholder can become an element. */
export const splitTemplate = (template = "") => template.split(/(\{\w+\})/).filter(Boolean);

/**
 * Tokens of a story page, keeping spaces intact. While reading, the first
 * `inked` words are ink; once done, understood words stay ink and the rest go
 * pale (before recognition finishes, a page that came through is all ink).
 */
export function pageWords(text = "", { scene = "page", verdict = null, inked = 0, understood = null } = {}) {
  let at = 0;
  return String(text).split(/(\s+)/).filter(Boolean).map((part) => {
    if (!part.trim()) return { text: part, isWord: false, isInk: false };
    const index = at;
    at += 1;
    let isInk = index < inked;
    if (scene === "done") {
      if (Array.isArray(understood)) isInk = Boolean(understood[index]);
      else if (verdict === "through") isInk = true;
    }
    return { text: part, isWord: true, isInk };
  });
}

/**
 * The two texts at the end, as in the café after the lesson: what Ramble wrote
 * with the voice over the goose, and what it wrote of the same sound without.
 */
export function gooseTexts(goose) {
  if (!goose || !hasWords(goose.withVoice)) return null;
  if (hasWords(goose.without)) {
    return { withLabel: "endWith", withText: goose.withVoice, withoutLabel: "endWithout", withoutText: goose.without };
  }
  return { withLabel: "endWith", withText: goose.withVoice, withoutLabel: "endWithoutNothing", withoutText: "" };
}

/**
 * What the page shows now. `event` is the latest `voice-game` event, or null on
 * the front page before a story starts.
 */
export function viewOf(event, story = null, { goose = null, problem = null, isTimedOut = false, isStarting = false } = {}) {
  const pages = story?.pages ?? [];
  const of = event?.of ?? (pages.length || 12);
  const lines = Array.isArray(event?.lines) ? event.lines : [];
  const base = {
    scene: "front",
    face: null,
    cue: null,
    h1: null,
    beaten: null,
    text: null,
    texts: [],
    pageIndex: null,
    pageText: "",
    words: [],
    hint: null,
    hasHintRoom: false,
    showPages: false,
    showCornerLeave: false,
    of,
    lines,
    isCounting: false,
    count: null,
    unwritten: null,
    goose: null,
    buttons: [],
    small: null,
    isLive: false,
    stage: { guests: [], playing: [], peeks: {} },
    problem: null,
    verdict: null,
    guest: null,
  };

  if (!event) {
    return {
      ...base,
      scene: "front",
      h1: "front",
      texts: [
        { kind: "text", key: "frontText" },
        { kind: "story", key: "story" },
        { kind: "text", key: "frontSpeakers" },
      ],
      small: "frontPrivacy",
      problem: problem ?? null,
      buttons: [
        { id: "begin", kind: "ink", does: "begin", isBusy: Boolean(isStarting) },
        { id: "notNow", kind: "quiet", does: "leave" },
      ],
      stage: { guests: ["goose"], playing: [], peeks: { goose: 0.94 } },
    };
  }

  const guests = Array.isArray(event.guests) ? event.guests : [];
  const playing = event.isNoisy ? guests : [];

  switch (event.scene) {
    case "room":
      return {
        ...base,
        scene: "room",
        face: "hushes",
        cue: "listen",
        h1: "roomTitle",
        text: "roomText",
        hint: event.hint ?? null,
        hasHintRoom: true,
        showPages: true,
        showCornerLeave: true,
        isLive: true,
        stage: { guests: [], playing: [], peeks: {} },
      };

    case "comes":
      return {
        ...base,
        scene: "comes",
        face: "hushes",
        cue: "listen",
        guest: event.guest ?? null,
        beaten: event.beaten ? `beaten.${event.beaten}` : null,
        h1: event.guest ? `comes.${event.guest}` : null,
        hint: event.hint ?? null,
        hasHintRoom: true,
        showPages: true,
        showCornerLeave: true,
        isLive: true,
        stage: { guests, playing, peeks: {} },
      };

    case "missing":
      return {
        ...base,
        scene: "missing",
        face: "sighs",
        cue: "trouble",
        guest: event.guest ?? null,
        h1: event.guest ? `missing.${event.guest}` : null,
        text: "missingText",
        hint: event.hint ?? null,
        hasHintRoom: true,
        showPages: true,
        showCornerLeave: true,
        buttons: [{ id: "alone", kind: "soft", does: "alone" }],
        isLive: true,
        stage: { guests, playing, peeks: {} },
      };

    case "page": {
      const pageIndex = Math.max(0, Math.min(pages.length ? pages.length - 1 : 0, event.page ?? 0));
      const pageText = pages[pageIndex] ?? "";
      return {
        ...base,
        scene: "page",
        face: "talks",
        cue: "readAloud",
        pageIndex,
        pageText,
        words: pageWords(pageText, { scene: "page", inked: event.inked ?? 0 }),
        hint: event.hint ?? null,
        hasHintRoom: true,
        showPages: true,
        showCornerLeave: true,
        buttons: [
          { id: "again", kind: "soft", does: "again" },
          { id: "next", kind: "soft", does: "next" },
        ],
        isLive: true,
        stage: { guests, playing, peeks: {} },
      };
    }

    case "done": {
      const verdict = event.verdict === "lost" ? "lost" : "through";
      // The page that just finished is always the last entry in `lines`.
      const rawIndex = lines.length ? lines.length - 1 : (event.page ?? 0);
      const pageIndex = Math.max(0, Math.min(pages.length ? pages.length - 1 : 0, rawIndex));
      const pageText = pages[pageIndex] ?? "";
      const doneLine = lines[rawIndex] ?? lines.at(-1) ?? null;
      return {
        ...base,
        scene: "done",
        face: verdict === "through" ? "smiles" : "sighs",
        cue: verdict === "through" ? "through" : "lost",
        verdict,
        pageIndex,
        pageText,
        words: pageWords(pageText, { scene: "done", verdict, inked: event.inked ?? 0, understood: doneLine?.understood ?? null }),
        hint: event.hint ?? null,
        hasHintRoom: true,
        showPages: true,
        showCornerLeave: true,
        isLive: true,
        stage: { guests, playing, peeks: {} },
      };
    }

    case "paused":
      return {
        ...base,
        scene: "paused",
        h1: "paused",
        text: "pausedText",
        problem: event.problem ?? problem ?? null,
        showPages: true,
        buttons: [
          { id: "go", kind: "ink", does: "resume", isBusy: Boolean(isStarting) },
          { id: "leave", kind: "quiet", does: "leave" },
        ],
        stage: { guests, playing: [], peeks: {} },
      };

    case "over": {
      const outcome = event.outcome ?? { understood: 0, words: 0, unwritten: 0, writing: 0, beaten: [] };
      const writing = outcome.writing ?? 0;
      const unwritten = outcome.unwritten ?? 0;
      const isCounting = writing > 0 && !isTimedOut;
      const missingPages = isCounting ? 0 : unwritten + writing;
      const count = isCounting
        ? { id: "counting" }
        : (outcome.words ?? 0) > 0
          ? { id: "endText", values: { n: outcome.understood ?? 0, of: outcome.words } }
          : null;
      const unwrittenText = missingPages > 0 ? { id: "endUnwritten", values: { n: missingPages } } : null;
      return {
        ...base,
        scene: "over",
        h1: endHeading(outcome.beaten),
        isCounting,
        count,
        unwritten: unwrittenText,
        goose: gooseTexts(goose),
        small: "credits",
        buttons: [
          { id: "nextStory", kind: "ink", does: "next-story", isBusy: Boolean(isStarting) },
          { id: "keepPicture", kind: "soft", does: "keep-picture", isDisabled: isCounting },
          { id: "done", kind: "quiet", does: "leave" },
        ],
        stage: { guests, playing: [], peeks: {} },
      };
    }

    default:
      return base;
  }
}

/** Joins pieces for a screen reader, ending bare cues with a stop so they don't run into the next sentence. */
function joinSpoken(...parts) {
  const clean = parts.map((one) => (one ? String(one).trim() : "")).filter(Boolean);
  if (!clean.length) return null;
  return clean.map((one, index) => (index < clean.length - 1 && !/[.?!…]$/.test(one) ? `${one}.` : one)).join(" ");
}

function formatPart(part, say, number) {
  if (!part) return "";
  if (!part.values) return say(part.id);
  const values = Object.fromEntries(Object.entries(part.values).map(([key, value]) => [key, typeof value === "number" ? number(value) : value]));
  return say(part.id, values);
}

/**
 * What a screen reader should hear on the transition from `prev` to `next`, or
 * null when nothing new should be read (never for individual inked words, wind
 * or loudness updates).
 */
export function announceOf(prev, next, { say, line = () => "", number = String }) {
  if (!next) return null;
  const isNewScene = !prev || prev.scene !== next.scene;

  switch (next.scene) {
    case "front":
      if (next.problem && !sameProblem(prev?.problem, next.problem)) return line(next.problem) || null;
      return null;

    case "room":
      if (isNewScene) return joinSpoken(say(next.cue), say(next.h1), say(next.text));
      if (next.hint && next.hint !== prev.hint) return say(next.hint);
      return null;

    case "comes":
      if (isNewScene || prev.guest !== next.guest) return joinSpoken(say(next.cue), next.beaten && say(next.beaten), next.h1 && say(next.h1));
      if (next.hint && next.hint !== prev.hint) return say(next.hint);
      return null;

    case "missing":
      if (isNewScene || prev.guest !== next.guest) return joinSpoken(next.h1 && say(next.h1), say(next.text));
      if (next.hint && next.hint !== prev.hint) return say(next.hint);
      return null;

    case "page":
      if (isNewScene || prev.pageIndex !== next.pageIndex) return joinSpoken(next.hint && say(next.hint), say(next.cue), next.pageText);
      if (next.hint && next.hint !== prev.hint) return say(next.hint);
      return null;

    case "done":
      if (isNewScene || prev.verdict !== next.verdict || prev.pageIndex !== next.pageIndex) return say(next.cue);
      return null;

    case "paused":
      if (isNewScene) return joinSpoken(say(next.h1), next.problem ? line(next.problem) : say(next.text));
      if (next.problem && !sameProblem(prev.problem, next.problem)) return line(next.problem) || null;
      return null;

    case "over": {
      const counts = joinSpoken(formatPart(next.count, say, number), formatPart(next.unwritten, say, number));
      if (isNewScene) return joinSpoken(say(next.h1), counts);
      if (prev.isCounting && !next.isCounting) return joinSpoken(next.h1 !== prev.h1 && say(next.h1), counts);
      return null;
    }

    default:
      return null;
  }
}

/** The words and figures placed on the saved picture. */
export function cardContent({ outcome, story, lines = [], say, number = String }) {
  const beaten = Array.isArray(outcome?.beaten) ? outcome.beaten : [];
  const head = say(isAllBeaten(beaten) ? "cardAll" : "cardSome");
  const text = (outcome?.words ?? 0) > 0 ? say("cardWords", { n: number(outcome.understood ?? 0), of: number(outcome.words) }) : "";
  return {
    lines,
    beaten,
    title: story?.title ?? "",
    words: { head, text, game: say("title") },
  };
}
