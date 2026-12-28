// One recording: who said what above, the voice below. Its words come from the
// app's own side when the page opens, and again when it has more of them.

import { app, attempt, complain, copy, downloadNews, invoke, line, refresh, setPreference, startDownload, tell } from "./app.js";
import { announce, clock, copyPill, morePill, note, pill, scrollPage, textTabs } from "./controls.js";
import { attribute, make, own, part, show } from "./dom.js";
import { footLine, pageWithFoot } from "./foot.js";
import { isActionKey, isPlainKey } from "./keys.mjs";
import { begun } from "./list-index.mjs";
import { canTranscribeAgain, isAsRead, momentsOf, momentsToCopy, pageHead, standOf, tabsOf, turnsOf, wordsToCopy } from "./recording-rules.mjs";
import { lengthSaid, whenSaid } from "./said-rules.mjs";
import { hasSound, sound } from "./sound.js";
import { theTalk } from "./talk.js";

/**
 * The file with words and sound that is made of a recording, by its id:
 * `{ step: "making" | "made" | "failed", problem }`. An hour of sound takes some
 * seconds, and whoever looks at something else meanwhile still hears of a failure.
 */
const files = new Map();
let open = null; // the id on the page

async function makeFile(row) {
  const turn = (step, problem = null) => {
    files.set(row.id, { step, problem });
    tell("recordingFile");
  };
  turn("making");
  if (open === row.id) announce(app.say.say("recording.makingPage"));
  try {
    await invoke("make_recording_page", { id: row.id, ...pageHead(row, app.say) });
    turn("made");
    if (open === row.id) announce(app.say.say("page.saved"));
    else files.delete(row.id);
  } catch (problem) {
    turn("failed", problem);
    if (open === row.id) {
      announce(line(problem));
      return;
    }
    files.delete(row.id);
    complain(problem);
  }
}
const isMaking = () => [...files.values()].some(({ step }) => step === "making");

/** The warnings that were said, by the id of their recording: the arrows of the list open its page each time they pass. */
const told = new Map();

/** How recordings are read, until the person reads them another way. */
let tab = "said";

export function recordingPage(frame, page) {
  const { say } = app;
  const [id] = page.ids;
  let row = frame.rowOf(id);
  let read = null; // what the app keeps of it: words, moments, sides
  let problem = null; // why it could not be read
  let turns = [];
  let moments = [];
  let isClosed = false;
  open = id;

  const over = make("p", { className: "said-over" });
  const titled = part(make("div", { className: "recording-title" }));
  const acts = part(make("div", { className: "recording-acts" }));
  const news = part(make("div", { className: "recording-news" }));
  const tabs = part(make("div", { className: "recording-tabs" }));
  const body = part(make("div", { className: "recording-body" }));
  const scroller = scrollPage("recording", over, make("div", { className: "recording-head" }, titled.host, acts.host), news.host, tabs.host, body.host);
  scroller.tabIndex = -1;
  const foot = footLine(frame, row, { flags: [] });
  const node = pageWithFoot(scroller, foot.node);
  let talk = null;

  // ---------- its words ----------
  let asked = 0;
  async function load() {
    const turn = (asked += 1);
    let answer = null;
    let why = null;
    try {
      answer = await invoke("get_meeting_transcript", { id });
    } catch (one) {
      why = one;
    }
    if (isClosed || turn !== asked) return;
    problem = why;
    if (why) announce(line(why));
    if (answer) {
      read = answer;
      turns = turnsOf(read.utterances ?? []);
      moments = momentsOf(read.flags ?? [], turns);
      foot.setFlags?.(moments.map(({ id: one, at, label }) => ({ id: one, at, label })));
    }
    draw();
  }

  // ---------- its name ----------
  let isNaming = false;
  let field = null;
  let name = row.title || null;
  function drawTitle() {
    titled.draw([isNaming, name, say], () => {
      if (isNaming) return (field = nameField());
      const button = make("button", { type: "button", className: "recording-name", title: say.say("window.rename"), dataset: { does: "rename" } }, name ? own(name) : say.when(begun(row)));
      button.addEventListener("click", startNaming);
      return make("h1", { className: "title" }, button);
    });
  }
  function startNaming() {
    isNaming = true;
    drawTitle();
    field.focus({ preventScroll: true });
    field.select();
  }
  function nameField() {
    const input = make("input", { type: "text", className: "well recording-field", value: name ?? "", placeholder: say.when(begun(row)), "aria-label": say.label("window.recordingName"), dir: "auto", autocomplete: "off", spellcheck: false, dataset: { does: "name" } });
    input.addEventListener("keydown", (event) => {
      if (!isActionKey(event) || !["Enter", "Escape"].includes(event.key)) return;
      event.preventDefault();
      event.stopPropagation();
      endNaming(event.key === "Enter");
      titled.host.querySelector("button")?.focus({ preventScroll: true });
    });
    // A click anywhere else keeps the name.
    input.addEventListener("blur", () => endNaming(true));
    return input;
  }
  /** However it ends, the name is kept once. */
  function endNaming(isKept) {
    if (!isNaming) return;
    isNaming = false;
    const next = field.value.trim() || null;
    const isNew = isKept && next !== name;
    const before = name;
    if (isNew) name = next;
    if (!isClosed) draw();
    if (isNew) keepName(next, before);
  }
  async function keepName(title, before) {
    if (await attempt("rename_meeting", { id, title })) return refresh.recordings();
    name = before;
    if (!isClosed) draw();
  }

  // ---------- what can be done ----------
  const names = { you: say.say("meetings.you"), them: say.say("meetings.them") };
  const shownTab = () => (tabsOf(moments).includes(tab) ? tab : "said");
  const again = () => attempt("transcribe_meeting", { id }).then(() => refresh.recordings());
  const againPill = () => pill({ label: say.label("recording.again"), does: "again", act: again });

  function drawActs() {
    const isSaid = shownTab() === "said";
    const isBusy = isMaking();
    const hadActs = acts.host.contains(document.activeElement);
    acts.draw([isSaid, turns.length > 0, isBusy, say], () => {
      const copies = copyPill({
        label: say.label("history.copy"), copied: say.label("history.copied"),
        act: () => copy(shownTab() === "said" ? wordsToCopy(turns, names, clock) : momentsToCopy(moments, clock)),
      });
      copies.disabled = isSaid && !turns.length;
      return [
        copies,
        pill({ label: say.label("page.make"), does: "make-page", isDisabled: isBusy, act: () => makeFile(row) }),
        morePill({
          items: () => [
            { label: say.say("window.rename"), does: "menu-rename", act: startNaming },
            canTranscribeAgain(row) && { label: say.label("recording.again"), does: "menu-again", act: again },
            { label: say.label("history.coverText"), does: "cover", act: () => setPreference("set_cover_history", { enabled: true }) },
            null,
            { label: say.label("meetings.openFolder"), does: "menu-folder", act: () => attempt("open_meetings_folder") },
            null,
            { label: say.label("history.delete"), does: "menu-delete", isDanger: true, act: () => frame.deleteSaid([id]) },
          ].filter((one) => one !== false),
        }),
      ];
    });
    if (hadActs && (!acts.host.contains(document.activeElement) || document.activeElement?.disabled)) {
      (acts.host.querySelector(".pill:not(:disabled)") ?? scroller).focus({ preventScroll: true });
    }
  }

  // ---------- what goes on with it, and what went wrong ----------
  const dots = () => make("i", { className: "dots3", "aria-hidden": "true" });
  const work = (text) => make("div", { className: "note" }, dots(), make("span", {}, text));

  function drawNews() {
    const file = files.get(id);
    const stand = read && standOf(row, read, turns);
    const warnings = stand?.warnings ?? [];
    const added = warnings.filter((one) => !told.get(id)?.includes(one));
    if (added.length) announce(added.map((one) => say.say(one)).join(" "));
    if (stand) told.set(id, warnings);
    news.draw([row.transcriptionState, warnings.join(), problem, file, say], () => [
      row.transcriptionState === "live" && work(say.label("meetings.transcribing")),
      file?.step === "making" && work(say.say("recording.makingPage")),
      file?.step === "made" && note(say.say("page.saved"), { icon: "done" }),
      file?.step === "failed" && note(line(file.problem), { control: pill({ label: say.label("voice.retry"), does: "make-page-again", act: () => makeFile(row) }) }),
      problem && note(line(problem), { control: pill({ label: say.label("voice.retry"), does: "read-again", act: load }) }),
      ...warnings.map((one) => note(say.say(one), { control: one === "recording.unfinished" && canTranscribeAgain(row) ? againPill() : undefined })),
    ]);
  }

  // ---------- the words, or the moments ----------
  function drawTabs() {
    const offered = tabsOf(moments);
    const chosen = shownTab();
    tabs.draw([offered.join(), moments.length, chosen, say], () => offered.length > 0 && textTabs({
      name: say.say("said.ways"),
      options: offered.map((one) => ({ id: one, label: one === "said" ? say.label("said.asSaid") : say.say("recording.moments", { n: say.number(moments.length) }) })),
      choice: chosen,
      choose(next) {
        tab = next;
        draw();
        talk?.again();
      },
    }));
  }

  function momentRow({ at, label, turn }) {
    const from = clock(at);
    const says = say.say("recording.playFrom", { time: from });
    const time = make("button", { type: "button", className: "change moment-time", title: says, "aria-label": says, disabled: !hasSound(row), dataset: { does: `moment-${at}` } }, from);
    time.addEventListener("click", () => sound.play(row, at));
    return make("div", { className: "moment" }, time, make("div", { className: "moment-words" },
      label && make("strong", {}, own(label)),
      turn && turns.some(({ name: one }) => one) && make("small", {}, names[turn.who]),
      turn ? own(turn.text, "p", "turn-words") : make("p", { className: "turn-words is-quiet" }, say.say("recording.nobody"))));
  }

  /** In place of the words: why there are none, and what helps. */
  function noWords({ title, detail }) {
    const waits = row.transcriptionState === "waitingForModel";
    const isMissing = waits && !app.model.ready && !app.model.previousReady;
    return make("div", { className: "recording-none" },
      title && make("h2", {}, say.label(title)),
      (detail || (waits && app.download)) && make("p", {}, waits && app.download ? downloadNews() : say.say(detail)),
      isMissing && !app.download && pill({ label: say.label("voice.download"), does: "get-model", act: startDownload }),
      canTranscribeAgain(row) && againPill());
  }

  function drawBody() {
    if (!read) return;
    const chosen = shownTab();
    const { instead } = standOf(row, read, turns);
    const from = chosen === "moments" ? [chosen, moments, say] : instead ? [chosen, turns, row.transcriptionState, app.model, app.download, say] : [chosen, turns, say];
    const hadBody = body.host.contains(document.activeElement);
    const isNew = body.draw(from, () => {
      if (chosen === "moments") return moments.map(momentRow);
      if (instead) return noWords(instead);
      if (talk?.turns !== turns) {
        talk?.close();
        talk = Object.assign(theTalk(row, turns, scroller, { canHear: hasSound(row) }), { turns, isNew: true });
      }
      return talk.node;
    });
    if (hadBody && !body.host.contains(document.activeElement)) {
      (body.host.querySelector("button:not(:disabled)") ?? scroller).focus({ preventScroll: true });
    }
    if (isNew && talk?.isNew && talk.node.isConnected) {
      talk.isNew = false;
      talk.begin();
    }
  }

  function draw() {
    over.textContent = [name && whenSaid(say, begun(row)), lengthSaid(say, row.duration)].filter(Boolean).join(" · ");
    drawTitle();
    drawActs();
    const hadNews = news.host.contains(document.activeElement);
    drawNews();
    drawTabs();
    drawBody();
    if (hadNews && !news.host.contains(document.activeElement)) {
      (news.host.querySelector("button:not(:disabled)") ?? body.host.querySelector("button:not(:disabled)") ?? scroller).focus({ preventScroll: true });
    }
    for (const { host } of [news, tabs]) show(host, host.childElementCount > 0);
    attribute(scroller, "aria-busy", row.transcriptionState === "live" ? "true" : null);
  }

  // What is marked with the pointer is copied through the app, as with the button:
  // the clipboard is told that these are private words.
  node.addEventListener("keydown", (event) => {
    if (event.key !== " " || !isPlainKey(event) || event.defaultPrevented || event.target.closest("button, input, [role=slider]")) return;
    event.preventDefault();
    // Held down it is still one press.
    if (!event.repeat) frame.playSaid(id);
  });

  draw();
  load();

  return {
    node,
    land: () => scroller.focus({ preventScroll: true }),
    paint(changed) {
      const next = frame.rowOf(id);
      if (!next) return; // it was deleted: the window goes on to something else
      if (next !== row) {
        const isSame = isAsRead(row, next);
        row = next;
        if (!isNaming) name = row.title || null;
        if (!isSame) load();
        foot.paint(row);
        draw();
      } else if (["recordingFile", "model"].some((one) => changed.has(one))) draw();
    },
    close() {
      endNaming(true);
      isClosed = true;
      open = null;
      if (files.get(id)?.step !== "making") files.delete(id);
      talk?.close();
      foot.close();
    },
  };
}
