// The recording that runs now: what is recorded, the words as they come, and at
// the foot the voice as wind in the reeds. The sun over them is the recording
// light, and a press on it stops the recording. What the last recording left to
// say stands here too, because it stands nowhere else.
//
// The words are not said by a screen reader as they come: a recording with this
// computer's sound would record that voice as well.

import { grow } from "../field.js";
import { app, copy, setPreference, whoIsHeard } from "./app.js";
import { ask, clock, copyPill, note, pill } from "./controls.js";
import { make, own, part, show, sign, write } from "./dom.js";
import { isOneSided, lastMarks, newest, reedsFor, showsWords, soundOf, warnsIn } from "./live-rules.mjs";
import { LONGEST, recorder } from "./recorder.js";
import { isLarge } from "./said-rules.mjs";
import { isCovered } from "./sound.js";

/** How often it is asked how loud it is. */
const HEARS = 66; // milliseconds
/** So far from its end the newest words count as in sight. */
const AT_THE_END = 24;

// The field listens to the size and the colours of the page as long as it is
// there, so there is one of them, and every page that opens takes it.
const canvas = make("canvas", { className: "live-reeds", "aria-hidden": "true" });
let reeds = null;

export function livePage(frame) {
  const { say } = app;
  let isClosed = false;

  const over = part(make("div", { className: "live-over" }));
  const warnings = part(make("div", { className: "live-warnings", role: "status" }));
  const marks = part(make("ul", { className: "live-marks", role: "list", "aria-label": say.say("window.flag") }));
  const head = make("div", { className: "live-head" }, over.host, warnings.host, marks.host);
  const words = part(make("div", { className: "live-column" }));
  const scroller = make("div", { className: "page live-words", tabIndex: -1 }, make("div", { className: "column" }, words.host));
  const latest = pill({ label: say.label("live.latest"), does: "latest", act: toLatest });
  latest.classList.add("live-latest");
  latest.hidden = true;
  const sun = make("button", { type: "button", className: "live-sun", title: say.label("meetings.stop"), "aria-label": say.label("meetings.stop"), dataset: { does: "sun" } });
  sun.addEventListener("click", () => recorder.stop());
  const field = make("div", { className: "live-field" }, canvas, sun);
  const node = make("div", { className: "live" }, head, make("div", { className: "live-middle" }, scroller, latest), field);

  // ---------- which sounds, and what is wrong ----------
  /** The one that hears this recording. Another choice in the middle is for the next one. */
  const microphone = () => recorder.microphone || app.microphones.inUse || say.label("settings.microphone");
  function soundLine() {
    if (recorder.phase === "paused") return say.label("take.paused");
    if (recorder.phase === "saving") return say.label("take.writing");
    return soundOf(recorder) === "both" ? say.say("live.both", { microphone: microphone() }) : microphone();
  }
  /** Only a recording of the microphone alone can be thrown away, and only while it stands still. */
  const throwAway = () => pill({
    label: say.label("meetings.delete"), kind: "quiet", does: "discard",
    act: (button) => ask(button, { title: say.say("live.discard"), text: say.say("live.discardWhy"), yes: say.label("history.delete"), isDanger: true, act: () => recorder.discard() }),
  });
  let warns = null;
  function drawHead() {
    const line = soundLine();
    const canGo = recorder.kind === "voice" && recorder.phase === "paused";
    over.draw([line, canGo, say], () => [make("h1", {}, line), canGo && throwAway()]);

    clearTimeout(warns);
    const left = ["live", "paused"].includes(recorder.phase) ? warnsIn(recorder, recorder.seconds(), LONGEST) : null;
    if (left > 0 && recorder.phase === "live") warns = setTimeout(drawHead, left * 1000 + 100);
    const isLost = isOneSided(recorder) && recorder.phase !== "saving";
    warnings.draw([isLost, left === 0, say], () => [
      isLost && note(say.say("live.onlyMicrophone")),
      left === 0 && note(say.say("live.endsSoon", { time: clock(LONGEST) }), { icon: null }),
    ]);
    const hasWarning = isLost || left === 0;
    show(warnings.host, hasWarning);
    node.classList.toggle("is-warned", hasWarning);

    marks.draw([recorder.flags, say], () => {
      const { marks: last, isMore } = lastMarks(recorder.flags);
      return [isMore && make("li", { "aria-hidden": "true" }, "…"), ...last.map((ms) => {
        const at = clock(ms / 1000);
        const says = say.say("live.marked", { time: at });
        return make("li", { title: says }, sign("ic-flag"), make("span", { "aria-hidden": "true" }, at), make("span", { className: "is-only-heard" }, says));
      })];
    });
    show(marks.host, recorder.flags.length > 0);
  }

  // ---------- the words ----------
  let isFollowing = true;
  const old = make("span", { className: "is-old" });
  const fresh = make("span", {});
  const said = own("", "p", "live-said");
  said.append(old, fresh);

  function drawWords() {
    const hadWords = words.host.contains(document.activeElement);
    if (recorder.left && !recorder.isRunning) {
      words.draw([recorder.left, isShown, isCovered(), say], () => leftBehind(recorder.left));
      if (hadWords && !words.host.contains(document.activeElement)) (words.host.querySelector(".live-left-acts .pill, .pill") ?? scroller).focus({ preventScroll: true });
      return;
    }
    const has = Boolean(app.liveWords.trim());
    const isHidden = has && isCovered();
    const comes = showsWords(recorder, { isCovered: isCovered(), isOnlyMe: whoIsHeard() === "only" });
    words.draw([has, isHidden, comes, say], () => {
      // The words are still written and kept: only the sight of them is put away.
      if (isHidden) return pill({ label: say.label("history.showText"), does: "show-text", act: () => setPreference("set_cover_history", { enabled: false }) });
      return has ? said : make("p", { className: "live-said is-help" }, say.say(comes ? "live.help" : "live.later"));
    });
    if (hadWords && !words.host.contains(document.activeElement)) scroller.focus({ preventScroll: true });
    if (!has || isHidden) return;
    const now = newest(app.liveWords);
    write(old, now.quiet);
    write(fresh, now.fresh);
    if (isFollowing) toLatest();
  }
  const sizes = () => `${words.host.offsetHeight} ${scroller.clientHeight}`;
  let followed = ""; // the sizes when the newest words were put in sight last
  function toLatest() {
    scroller.scrollTop = scroller.scrollHeight;
    followed = sizes();
  }
  scroller.addEventListener("scroll", () => {
    const isAtEnd = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= AT_THE_END;
    // Words that have less room are not words that somebody scrolled up.
    isFollowing = isAtEnd || (isFollowing && sizes() !== followed);
    const isAway = !isFollowing && recorder.isRunning;
    if (latest.hidden !== isAway) return;
    // A button that goes while it has the keyboard gives it to the words.
    if (!isAway && latest === document.activeElement) scroller.focus({ preventScroll: true });
    latest.hidden = !isAway;
  }, { passive: true });
  // A warning or a lower window takes some of the height, larger text needs more, and the newest words stay in sight.
  const resized = new ResizeObserver(() => isFollowing && toLatest());
  resized.observe(scroller);
  resized.observe(words.host);

  // ---------- what the last one left to say ----------
  let isShown = false; // covered words that were asked for
  function leftBehind({ words: text, note: why }) {
    const isHidden = Boolean(text) && isCovered() && !isShown;
    return make("div", { className: "live-left" },
      why ? make("h1", { className: text ? "" : "live-said" }, say.say(why)) : make("h1", { className: "is-only-heard" }, say.label("window.lastRecording")),
      text && !why && note(say.say("live.unkept"), { icon: null }),
      isHidden && pill({ label: say.label("history.showText"), does: "show-text", act: () => ((isShown = true), drawWords()) }),
      text && !isHidden && own(text, "p", `live-said${isLarge(text) ? "" : " is-long"}`),
      make("div", { className: "live-left-acts" },
        text && copyPill({ label: say.label("history.copy"), copied: say.label("history.copied"), act: () => copy(text) }),
        pill({ label: say.label("stats.close"), kind: text ? "soft" : "ink", does: "close", act: () => {
          recorder.putAway();
          frame.go({ name: "home" });
        } })));
  }

  // ---------- the voice ----------
  let hears = null;
  let isAsking = false;
  /** How loud it is, asked once at a time: an answer that is late does not let the questions pile up. */
  async function hear() {
    if (isAsking || document.hidden) return;
    isAsking = true;
    const level = await recorder.level();
    isAsking = false;
    if (!isClosed && recorder.phase === "live") reeds?.level(level);
  }
  /** The colours of a canvas are known once it stands on the page. Before that the reeds would be painted in none. */
  let isThere = false;
  function drawField() {
    const { phase, isRunning } = recorder;
    if ((!isRunning || phase !== "live") && document.activeElement === sun) scroller.focus({ preventScroll: true });
    show(field, isRunning);
    show(sun, phase === "live");
    const next = isThere && reedsFor(phase);
    if (next) {
      reeds ??= grow(canvas, { size: "stage", seed: 7 });
      reeds.phase(next);
    }
    if ((phase === "live") === (hears !== null)) return;
    clearInterval(hears);
    hears = phase === "live" ? setInterval(hear, HEARS) : null;
  }

  function draw() {
    const isRunning = recorder.isRunning;
    // Nothing runs and nothing is left to say: there is nothing to see here.
    if (!isRunning && !recorder.left) return queueMicrotask(() => !isClosed && !recorder.isRunning && !recorder.left && frame.go({ name: "home" }));
    show(head, isRunning);
    if (isRunning) drawHead();
    else {
      if (document.activeElement === latest) scroller.focus({ preventScroll: true });
      latest.hidden = true;
    }
    node.classList.toggle("is-over", !isRunning);
    drawField();
    drawWords();
  }

  draw();
  // The page is put on the sheet as soon as it is made.
  queueMicrotask(() => {
    if (isClosed) return;
    isThere = true;
    drawField();
  });
  return {
    node,
    land: () => (recorder.isRunning ? scroller : (node.querySelector(".live-left-acts .pill") ?? scroller)).focus({ preventScroll: true }),
    paint(changed) {
      if (["recorder", "microphones", "voiceLock", "preferences"].some((one) => changed.has(one))) draw();
      else if (changed.has("liveWords")) drawWords();
    },
    close() {
      isClosed = true;
      clearInterval(hears);
      clearTimeout(warns);
      resized.disconnect();
      reeds?.clear();
    },
  };
}
