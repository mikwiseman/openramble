// Reed aloud: a story of twelve pages read aloud while noisier guests join in.
// The app runs the microphone, noise and recognition; this page draws what the
// latest `voice-game` event says and sends the person's choices back.

import { fill } from "../l10n.mjs";
import { app, complain, invoke, line, listen } from "./app.js";
import { announce, changeWord, note, pill } from "./controls.js";
import { make, own, part, reduced, show, write } from "./dom.js";
import { draw } from "./folk.js";
import { announceOf, availableRounds, cardContent, COUNTING_WAIT, FACES, roundWordKey, splitTemplate, storyLabel, SVG, viewOf } from "./game-rules.mjs";
import { postcard } from "./postcard.js";
import { recorder } from "./recorder.js";
import { stage } from "./stage.js";

/** A key that is held presses a button once, as in voice.js. */
function pressOnce(node) {
  node.addEventListener("keydown", (event) => {
    if (event.repeat && ["Enter", " "].includes(event.key) && event.target.closest("button")) event.preventDefault();
  });
  return node;
}

// ---------- the door label, shared with the voice lesson and Settings ----------

const doors = new Map();
const pendingDoors = new Map();

/**
 * The label of the door to the game, from `words.door` in `language`. Returns
 * it at once when cached, or null and calls `then` once `voice_game_story` answers.
 */
export function doorLabel(language, then) {
  if (doors.has(language)) return doors.get(language);
  let request = pendingDoors.get(language);
  if (!request) {
    request = invoke("voice_game_story", { story: null })
      .then((story) => {
        const label = story?.words?.door || null;
        if (label && app.say?.language === language) doors.set(language, label);
        return label;
      })
      .catch(() => null)
      .finally(() => pendingDoors.delete(language));
    pendingDoors.set(language, request);
  }
  if (then) request.then((label) => label && app.say?.language === language && then(label));
  return null;
}

// ---------- twelve small reeds at the top ----------

/** Twelve small reeds: what came through stands by height, what was lost lies down. */
function drawPages(lines, of) {
  const count = Math.max(1, of || 12);
  const node = document.createElementNS(SVG, "svg");
  node.setAttribute("viewBox", `0 0 ${count * 11} 26`);
  node.setAttribute("class", "pages");
  node.setAttribute("aria-hidden", "true");
  for (let at = 0; at < count; at += 1) {
    const one = lines[at];
    const x = 4 + at * 11;
    const path = document.createElementNS(SVG, "path");
    const height = one ? Math.max(0, Math.min(1, one.height ?? 0)) : 0;
    const tall = one ? 8 + height * 16 : 0;
    path.setAttribute(
      "d",
      !one ? `M${x} 25v-4` : one.verdict === "lost" ? `M${x - 3} 24.5h8` : `M${x} 25Q${x} ${25 - tall * 0.6} ${x + 4.5} ${25 - tall}`,
    );
    path.setAttribute("class", one ? `is-${one.verdict}` : at === lines.length ? "is-next" : "");
    node.append(path);
  }
  return node;
}

const pagesKey = (lines, of) => `${of}|${lines.map((one) => `${one.verdict}:${Math.round((one.height ?? 0) * 100)}`).join(",")}`;
const stageKey = ({ guests, playing, peeks }) => `${guests.join(",")}|${playing.join(",")}|${JSON.stringify(peeks)}`;

// ---------- the page ----------

export function gamePage(frame) {
  // One microphone, one job: a recording of the voice waits.
  if (recorder.kind === "voice") recorder.stopHearing();

  let story = null;
  let round = "noise";
  let lastEvent = null;
  let goose = null;
  let askedGoose = false;
  let actionProblem = null;
  let isStarting = false;
  let isSaving = false;
  let savedPicture = false;
  let isTimedOut = false;
  let countingTimer = null;
  let runId = 0;
  let wind = 0;
  let loud = {};
  let currentView = null;
  let announcedView = null;
  let shownFace; // none yet, and null is a page without a face
  let shownStage = null;
  let wantsFocus = false;
  let isClosed = false;
  let hasLeft = false;
  let stopListening = null;

  const face = draw("face");
  const cueText = make("span");
  const langTag = make("span", { className: "game-lang" });
  const cueRow = make("div", { className: "game-cue" }, face.node, make("div", { className: "game-cue-text" }, cueText, langTag));
  const pagesHost = part(make("div", { className: "game-pages" }));
  const cornerHost = part(make("div", { className: "game-corner" }));
  const head = make("header", { className: "game-head" }, make("div", { className: "game-head-lead", "aria-hidden": "true" }), pagesHost.host, cornerHost.host);

  const wordsNode = make("p", { className: "game-words", dir: "auto" });
  let wordsKey = null;
  let wordSpans = [];

  const sceneHost = part(make("div", { className: "game-scene" }));
  const hintNode = make("p", { className: "game-hint" });
  const problemHost = part(make("div", { className: "game-problem" }));
  const savedHost = part(make("div", { className: "game-saved" }));
  const body = make("div", { className: "column game-body" }, cueRow, sceneHost.host, wordsNode, hintNode, problemHost.host, savedHost.host);
  const scroller = make("div", { className: "scroller" }, body);

  const stageHost = make("div", { className: "game-stage", "aria-hidden": "true" });
  const actsHost = part(make("div", { className: "game-acts" }));
  const smallNode = make("p", { className: "game-small" });
  const foot = make("footer", { className: "game-foot" }, actsHost.host, smallNode);

  const node = pressOnce(make("div", { className: "page game", dataset: { scene: "front" } }, head, scroller, stageHost, foot));

  const field = stage(stageHost, {
    wind: () => {
      if (currentView?.face === "talks") {
        if (reduced.matches) face.parts.talks.removeAttribute("transform");
        else face.parts.talks.setAttribute("transform", `translate(60 84) scale(${(0.7 + wind * 0.4).toFixed(2)} ${(0.14 + wind * 1.2).toFixed(2)}) translate(-60 -84)`);
      }
      return wind;
    },
    loudOf: (name) => loud[name] ?? 0,
  });

  const say = (id, values) => {
    const raw = story?.words?.[id] ?? "";
    return values ? fill(raw, values) : raw;
  };
  const number = (value) => app.say.number(value);

  /** Leaves the game on the app's side once, however the page is closed. */
  function leaveOnce() {
    if (hasLeft) return;
    hasLeft = true;
    invoke("leave_voice_game").catch(() => {});
  }

  function clearCounting() {
    clearTimeout(countingTimer);
    countingTimer = null;
  }

  function setFace(next) {
    if (next === shownFace) return;
    shownFace = next;
    show(cueRow, Boolean(next));
    if (!next) return;
    for (const name of FACES) face.parts[name].style.display = name === next ? "" : "none";
    if (next !== "talks") face.parts.talks.removeAttribute("transform");
  }

  // ---------- commands ----------

  async function loadStory(index = null, targetRound = round) {
    // Keep Begin and the choosers on the same set while its pages are in flight.
    if (isStarting || lastEvent) return;
    isStarting = true;
    actionProblem = null;
    render();
    const asked = runId;
    const args = targetRound === "noise" ? { story: index } : { story: index, round: targetRound };
    try {
      const loaded = await invoke("voice_game_story", args);
      if (isClosed || asked !== runId) return null;
      isStarting = false;
      if (!loaded) {
        render();
        return null;
      }
      round = targetRound;
      story = loaded;
      if (loaded.words?.door) doors.set(app.say.language, loaded.words.door);
      render();
      if (wantsFocus) {
        wantsFocus = false;
        land();
      }
      return loaded;
    } catch (problem) {
      if (isClosed || asked !== runId) return null;
      isStarting = false;
      actionProblem = problem;
      render();
      return null;
    }
  }

  async function beginGame(chosen = story) {
    if (isStarting || lastEvent || !chosen) return;
    if (recorder.kind === "voice") recorder.stopHearing();
    isStarting = true;
    actionProblem = null;
    savedPicture = false;
    complain(null);
    const mine = runId;
    render();
    try {
      const args = round === "noise" ? { story: chosen.index } : { story: chosen.index, round };
      await invoke("start_voice_game", args);
      if (isClosed || mine !== runId) return;
      isStarting = false;
      render();
    } catch (problem) {
      if (isClosed || mine !== runId) return;
      isStarting = false;
      actionProblem = problem;
      render();
    }
  }

  async function resumeGame() {
    if (isStarting) return;
    if (recorder.kind === "voice") recorder.stopHearing();
    isStarting = true;
    actionProblem = null;
    const mine = runId;
    render();
    try {
      await invoke("voice_game_says", { what: "resume" });
      if (isClosed || mine !== runId) return;
      isStarting = false;
      render();
    } catch (problem) {
      if (isClosed || mine !== runId) return;
      isStarting = false;
      actionProblem = problem;
      render();
    }
  }

  async function nextStory() {
    if (isStarting || !story) return;
    if (recorder.kind === "voice") recorder.stopHearing();
    isStarting = true;
    actionProblem = null;
    complain(null);
    const mine = (runId += 1);
    const nextIndex = story.count > 0 ? (story.index + 1) % story.count : 0;
    render();
    try {
      const storyArgs = round === "noise" ? { story: nextIndex } : { story: nextIndex, round };
      const loaded = await invoke("voice_game_story", storyArgs);
      if (isClosed || mine !== runId) return;
      if (!loaded) {
        isStarting = false;
        render();
        return;
      }
      story = loaded;
      if (loaded.words?.door) doors.set(app.say.language, loaded.words.door);
      clearCounting();
      goose = null;
      askedGoose = false;
      isTimedOut = false;
      savedPicture = false;
      wind = 0;
      loud = {};
      const startArgs = round === "noise" ? { story: loaded.index } : { story: loaded.index, round };
      await invoke("start_voice_game", startArgs);
      if (isClosed || mine !== runId) return;
      isStarting = false;
      render();
    } catch (problem) {
      if (isClosed || mine !== runId) return;
      isStarting = false;
      lastEvent = null;
      actionProblem = problem;
      render();
    }
  }

  async function keepPicture() {
    if (isSaving || !story || !lastEvent) return;
    isSaving = true;
    savedPicture = false;
    render();
    try {
      const data = cardContent({ outcome: lastEvent.outcome, story, lines: lastEvent.lines ?? [], say, number });
      const bytes = await postcard(data);
      await invoke("save_picture", bytes, { headers: { "x-ramble-picture": "goose" } });
      if (isClosed) return;
      complain(null);
      savedPicture = true;
    } catch (problem) {
      if (!isClosed) complain(problem?.id ? problem : { id: "error.picture", with: { detail: String(problem?.message ?? problem) } });
    } finally {
      isSaving = false;
      if (!isClosed) render();
    }
  }

  async function askGoose() {
    askedGoose = true;
    const mine = runId;
    const heard = await invoke("voice_game_over_the_goose").catch(() => null);
    if (isClosed || mine !== runId || !heard) return;
    goose = heard;
    render();
  }

  function actFor(does) {
    switch (does) {
      case "begin": return () => beginGame();
      case "leave": return () => frame.leave();
      case "again": return () => invoke("voice_game_says", { what: "again" }).catch(complain);
      case "next": return () => invoke("voice_game_says", { what: "next" }).catch(complain);
      case "alone": return () => invoke("voice_game_says", { what: "alone" }).catch(complain);
      case "resume": return () => resumeGame();
      case "next-story": return () => nextStory();
      case "keep-picture": return () => keepPicture();
      default: return () => {};
    }
  }

  // ---------- drawing ----------

  function roundList() {
    if (Array.isArray(story?.rounds) && story.rounds.length) return story.rounds;
    return availableRounds({ dictationLanguages: story?.dictationLanguages ?? app.languages ?? [] });
  }

  function roundRow() {
    const options = roundList();
    const template = say("round");
    if (options.length <= 1 || !template) return null;
    const chooser = changeWord({
      value: say(roundWordKey(round)),
      name: storyLabel(template),
      does: "round",
      isName: true,
      items: () => options.map((id) => ({
        label: say(roundWordKey(id)),
        isName: true,
        isChosen: id === round,
        act: () => id !== round && loadStory(0, id),
      })),
    });
    const parts = splitTemplate(template).map((piece) => (piece === "{word}" ? chooser : piece));
    return make("p", { className: "game-say" }, parts);
  }

  function storyRow(template) {
    const titles = story.titles ?? [story.title];
    const chooser = changeWord({
      value: story.title,
      name: storyLabel(template),
      does: "story",
      isName: true,
      items: () => titles.map((title, index) => ({
        label: title,
        isName: true,
        isChosen: index === story.index,
        act: () => index !== story.index && loadStory(index, round),
      })),
    });
    const parts = splitTemplate(template).map((piece) => (piece === "{word}" ? chooser : piece));
    return make("p", { className: "game-say" }, parts);
  }

  function formatCount(partData) {
    if (!partData) return "";
    if (!partData.values) return say(partData.id);
    const values = Object.fromEntries(Object.entries(partData.values).map(([key, value]) => [key, typeof value === "number" ? number(value) : value]));
    return say(partData.id, values);
  }

  function sceneNodes(view) {
    if (!story) return [];
    switch (view.scene) {
      case "front":
        return [
          make("h1", { className: "game-title" }, say(view.h1)),
          roundRow(),
          ...view.texts.map((item) => (item.kind === "story" ? storyRow(say(item.key)) : make("p", { className: "game-say" }, say(item.key)))),
        ];
      case "room":
      case "missing":
      case "paused":
        return [
          view.h1 && make("h1", { className: "game-title" }, say(view.h1)),
          view.text && make("p", { className: "game-say" }, say(view.text)),
        ];
      case "comes":
        return [
          view.beaten && make("p", { className: "game-say" }, say(view.beaten)),
          view.h1 && make("h1", { className: "game-title" }, say(view.h1)),
        ];
      case "over": {
        const countText = formatCount(view.count);
        const bonusText = formatCount(view.bonusCount);
        const unwrittenText = formatCount(view.unwritten);
        const gooseBlock = view.goose && make("div", { className: "cafe game-goose" },
          make("p", { className: "cafe-over game-goose-lead" }, say(view.goose.withLabel)),
          own(view.goose.withText, "p", "cafe-with"),
          make("p", { className: "cafe-over" }, say(view.goose.withoutLabel)),
          view.goose.withoutText && own(view.goose.withoutText, "p", "cafe-without"),
        );
        return [
          make("h1", { className: "game-title" }, say(view.h1)),
          countText && make("p", { className: "game-say" }, countText),
          bonusText && make("p", { className: "game-say" }, bonusText),
          unwrittenText && make("p", { className: "game-say" }, unwrittenText),
          gooseBlock,
        ];
      }
      default:
        return [];
    }
  }

  function paintWords(view) {
    const isReading = view.scene === "page" || view.scene === "done";
    show(wordsNode, isReading);
    if (!isReading) return;
    const key = `${story?.id ?? ""}|${view.pageIndex}|${view.pageText}`;
    if (key !== wordsKey) {
      wordsKey = key;
      wordSpans = [];
      wordsNode.lang = app.say.language;
      wordsNode.replaceChildren(...view.words.map((token) => {
        if (!token.isWord) return token.text;
        const span = make("span", { className: token.isInk ? "is-ink" : "" }, token.text);
        wordSpans.push(span);
        return span;
      }));
      return;
    }
    let at = 0;
    for (const token of view.words) {
      if (!token.isWord) continue;
      const span = wordSpans[at];
      if (span) span.classList.toggle("is-ink", token.isInk);
      at += 1;
    }
  }

  function render() {
    if (isClosed) return;
    const prev = currentView;
    const view = viewOf(lastEvent, story, { round, goose, problem: actionProblem, isTimedOut, isStarting });
    currentView = view;

    const hadKeyboard = node.contains(document.activeElement);
    if (node.dataset.scene !== view.scene) node.dataset.scene = view.scene;

    // Header: twelve small reeds and corner Finish pill.
    show(head, view.showPages || view.showCornerLeave);
    pagesHost.draw([view.showPages, view.showPages ? pagesKey(view.lines, view.of) : ""], () =>
      (view.showPages ? [drawPages(view.lines, view.of)] : []));
    cornerHost.draw([view.showCornerLeave, story?.words?.leave], () =>
      (view.showCornerLeave && story ? [pill({ label: say("leave"), kind: "quiet", does: "leave", act: () => frame.leave() })] : []));

    // Face and cue.
    setFace(view.face);
    write(cueText, view.cue && story ? say(view.cue) : "");
    write(langTag, view.languageTag ?? "");
    show(langTag, Boolean(view.languageTag));

    // Scene body.
    const sceneSignature = [
      round, story?.id, story?.index, view.scene, view.h1, view.beaten, view.text,
      view.isCounting, JSON.stringify(view.count), JSON.stringify(view.bonusCount),
      JSON.stringify(view.unwritten), JSON.stringify(view.goose),
    ];
    sceneHost.draw(sceneSignature, () => sceneNodes(view));
    paintWords(view);

    // Hint line with steady room while playing.
    show(hintNode, view.hasHintRoom);
    write(hintNode, view.hint && story ? say(view.hint) : "");

    // Problems (from start/resume/paused or save_picture).
    const shownProblem = view.problem ?? app.problem;
    problemHost.draw([JSON.stringify(shownProblem)], () => (shownProblem ? [note(line(shownProblem))] : []));
    savedHost.draw([savedPicture], () => (savedPicture ? [note(app.say.say("stats.saved"), { icon: "done" })] : []));

    // Footer pills and small caption.
    const buttons = view.buttons.map((one) => ({
      ...one,
      label: story ? say(one.id) : "",
      isBusy: Boolean(one.isBusy),
      isDisabled: Boolean(one.isDisabled || (one.does === "keep-picture" && isSaving)),
    }));
    const buttonKey = buttons.map((one) => `${one.does}:${one.kind}:${one.isBusy}:${one.isDisabled}:${one.label}`).join("|");
    actsHost.draw([buttonKey], () =>
      (story
        ? buttons.map((one) =>
            pill({
              label: one.label, kind: one.kind, isLarge: true, isDisabled: one.isDisabled,
              "aria-disabled": one.isBusy ? "true" : undefined, does: one.does, act: actFor(one.does),
            }),
          )
        : []));
    write(smallNode, view.small && story ? say(view.small) : "");

    // Stage and red sun.
    field.live(view.isLive);
    field.rest(!app.isFocused && !view.isLive);
    const nextStage = stageKey(view.stage);
    if (nextStage !== shownStage) {
      shownStage = nextStage;
      field.show(view.stage.guests, { playing: view.stage.playing, peeks: view.stage.peeks });
    }

    // End-of-story timer and best goose comparison.
    if (view.scene === "over") {
      if (view.isCounting && !countingTimer) {
        countingTimer = setTimeout(() => {
          countingTimer = null;
          isTimedOut = true;
          render();
        }, COUNTING_WAIT * 1000);
      } else if (!view.isCounting) {
        clearCounting();
        // The count can time out while the better goose page is still
        // being written. Ask once both pages have had their turn.
        if (view.round === "noise" && !askedGoose && !lastEvent.outcome?.writing) askGoose();
      }
    } else {
      clearCounting();
    }

    // Keep keyboard focus on the page when a scene replaces its buttons.
    if (prev?.scene !== view.scene) {
      scroller.scrollTop = 0;
      if (hadKeyboard && !node.contains(document.activeElement)) land();
    }

    // Screen reader announcement only on meaningful transitions, never per inked word.
    if (story) {
      const spoken = announceOf(announcedView, view, { say, line, number });
      announcedView = view;
      if (spoken) announce(spoken);
    }
  }

  function land() {
    if (!story) {
      wantsFocus = true;
      return;
    }
    const target =
      actsHost.host.querySelector(".pill.is-ink:not(:disabled)") ??
      actsHost.host.querySelector("button:not(:disabled)") ??
      cornerHost.host.querySelector("button:not(:disabled)");
    target?.focus({ preventScroll: true });
  }

  // ---------- events from the app ----------

  listen("voice-game", (event) => {
    if (isClosed || !event || (event.round && event.round !== round)) return;
    lastEvent = event;
    actionProblem = null;
    wind = Math.max(0, Math.min(1, event.wind ?? 0));
    loud = event.loud ?? {};
    render();
  }).then((unlisten) => {
    if (isClosed) unlisten();
    else stopListening = unlisten;
  });

  loadStory(null);

  return {
    node,
    paint(changed) {
      if (changed.has("focus")) field.rest(!app.isFocused && !currentView?.isLive);
      if (currentView?.isLive) {
        const takesMic =
          (changed.has("recorder") && recorder.isRunning) ||
          (changed.has("phase") && ["starting", "listening", "handsFree"].includes(app.phase));
        if (takesMic) invoke("voice_game_says", { what: "halt" }).catch(() => {});
      }
      if (changed.has("problem")) render();
    },
    land,
    close() {
      isClosed = true;
      clearCounting();
      stopListening?.();
      field.close();
      if (app.problem) complain(null);
      leaveOnce();
    },
  };
}
