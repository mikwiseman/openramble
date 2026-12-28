// How Ramble works: a page to read, with a way back. All that the guide of the
// old window said is here, one part under another.

import { app } from "./app.js";
import { keyCap, pageTitle, pill, scrollPage, textTabs } from "./controls.js";
import { make, own, part } from "./dom.js";

/** The examples: what was said and what was typed for it, by the name of the pair in the tables. */
const EXAMPLES = {
  en: [["guide.exampleCorrection", "correction.en"], ["guide.exampleFillers", "fillers.en"], ["guide.exampleAddress", "address.en"], ["guide.exampleRussian", "fillers.ru"]],
  ru: [["guide.exampleCorrection", "correction.ru"], ["guide.exampleFillers", "fillers.ru"], ["guide.exampleAddress", "address.en"]],
};

export function guidePage(frame) {
  const { say } = app;
  const isLinux = app.platform.os === "linux";
  /** A paragraph, with keys and names inside its sentence. */
  const words = (id, inside) => {
    const paragraph = make("p");
    say.into(paragraph, id, inside);
    return paragraph;
  };
  const item = (title, ...about) => make("div", { className: "guide-item" }, make("h3", {}, title), ...about);
  const about = (title, text, inside) => item(say.label(title), words(text, inside));
  const chapter = (id, ...items) => make("section", { className: "guide-part", "aria-labelledby": id }, make("h2", { id }, say.label(id)), ...items);
  const spoken = (name) => ({ english: say.say(`commands.${name}.en`), russian: say.say(`commands.${name}.ru`) });

  const face = {
    listening: () => make("span", { className: "sky" }, make("i"), make("i"), make("i")),
    writing: () => make("span", { className: "dots3" }),
    done: () => make("i", { className: "sg done" }),
    need: () => make("i", { className: "sg need" }),
  };
  const sign = (drawn, name, meaning) =>
    make("li", {}, make("span", { className: "face", "aria-hidden": "true" }, drawn()), make("span", {}, make("b", {}, say.label(name)), make("span", {}, say.say(meaning))));

  // What was said, or what was typed for it.
  let shows = "typed";
  const exampleTabs = part(make("div"));
  const exampleList = make("dl", { "aria-live": "polite" });
  const examples = make("div", { className: "examples" }, exampleTabs.host, exampleList);
  const drawExamples = () => {
    exampleTabs.draw([shows], () =>
      textTabs({
        name: say.say("guide.compare"), isSmall: true, does: "example", choice: shows,
        options: [{ id: "said", label: say.label("guide.said") }, { id: "typed", label: say.label("guide.typed") }],
        choose: (next) => {
          shows = next;
          drawExamples();
        },
      }));
    exampleList.replaceChildren(...EXAMPLES[say.language === "ru" ? "ru" : "en"].flatMap(([name, pair]) =>
      // English or Russian speech, whatever the window reads in.
      [make("dt", {}, say.label(name)), own(say.say(shows === "said" ? `said.${pair}` : `typed.${pair}`), "dd")]));
  };
  drawExamples();

  const back = pill({ label: say.label("wizard.back"), icon: "il-back", kind: "soft", does: "back", act: () => frame.leave() });
  const file = make("code", { dir: "ltr" }, "dictionary.json");
  const node = scrollPage("guide",
    make("div", { className: "guide-back" }, back),
    pageTitle(say.label("guide.open")),
    chapter("guide.dictation",
      item([say.label("guide.hold"), " ", keyCap()], words("guide.holdText"), words("dictating.handsFree", { key: keyCap() })),
      item(say.label("welcome.waiting"), words("guide.waitingHere", { key: keyCap(), later: say.label("take.later") })),
      about("guide.clipboard", "guide.clipboardText"),
      item(say.label("guide.signs"), make("ul", { className: "signs", role: "list" },
        sign(face.listening, "take.listening", "sign.listeningText"),
        sign(face.writing, "take.writing", "sign.writingText"),
        sign(face.done, "sign.done", "sign.doneText"),
        sign(face.need, "sign.needsYou", "sign.needsYouText")))),
    chapter("cleanVerbatim",
      item(say.label("guide.rules"), words("guide.rulesText"), words("guide.rulesLanguages"), examples),
      about("guide.scratch", "guide.scratchText", spoken("scratch")),
      about("guide.newLine", "guide.newLineText", spoken("newLine"))),
    chapter("terms.title",
      about("guide.developer", "guide.developerText"),
      item(say.label("guide.teach"), words("guide.dictionaryHere", { terms: say.label("terms.title") })),
      about("guide.dictionary", "guide.dictionaryText", { file })),
    chapter("guide.noisyRooms", about("guide.noisyVoiceLock", "guide.noisyVoiceLockText"), about("guide.noisyEveryMic", "guide.noisyEveryMicText")),
    chapter("window.everything",
      item(say.label("window.dictations"), words("guide.saidHere")),
      item(say.label("meetings.title"), words("meetings.note")),
      // Only where the desktop has a place for it.
      app.platform.tray && about("guide.tray", "guide.trayText", { switch: say.label(isLinux ? "startup.linux" : "startup.windows") })),
    chapter("guide.privacy",
      about("guide.languages", "guide.languagesText"),
      about("guide.offline", "guide.offlineText"),
      isLinux && about("guide.clipboardHistory", "guide.clipboardHistoryText"),
      about("guide.network", "guide.networkText")));

  return { node, paint() {}, land: () => back.focus({ preventScroll: true }) };
}
