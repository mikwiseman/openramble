// The rows of Settings about the app itself.

import { app, attempt, complain, downloadNews, invoke, line, setPreference, startDownload, tell } from "./app.js";
import { announce, choiceWord, pill, progress, settingRow } from "./controls.js";
import { attribute, make, part, write } from "./dom.js";
import { limits as limitsOf, modelAction, modelState } from "./settings-rules.mjs";
import { drawnRow, fact, hint, turnRow } from "./settings-rows.js";

// ---------- light and dark ----------

const APPEARANCE = "rambleAppearance";
const APPEARANCES = ["system", "light", "dark"];
function chosenAppearance() {
  try {
    const kept = localStorage.getItem(APPEARANCE);
    return APPEARANCES.includes(kept) ? kept : "system";
  } catch {
    return "system";
  }
}
/** appearance.js colours the page, and hears of a choice as it does of one made in another window. */
function chooseAppearance(choice) {
  try {
    localStorage.setItem(APPEARANCE, choice);
    complain(null);
  } catch (problem) {
    complain({ id: "error.settings", with: { detail: problem.message } });
  }
  dispatchEvent(new StorageEvent("storage", { key: APPEARANCE }));
  tell("appearance");
}

function appearance() {
  return drawnRow(() => [chosenAppearance()], () => {
    const title = app.say.label("appearance.title");
    return settingRow({
      id: "appearance", title,
      control: choiceWord({ name: title, does: "appearance", options: APPEARANCES.map((id) => ({ id, label: app.say.label(`appearance.${id}`) })), choice: chosenAppearance(), choose: chooseAppearance }),
    });
  });
}

const solid = () =>
  turnRow({
    id: "solid", title: "privacy.solidSurfaces", says: () => app.say.say("privacy.solidSurfacesNote"),
    isOn: () => Boolean(app.preferences.solidSurfaces), turn: (enabled) => setPreference("set_solid_surfaces", { enabled }),
  });

// ---------- the language, and the start ----------

function language() {
  return drawnRow(() => [app.say], () => {
    const title = app.say.label("settings.language");
    return settingRow({
      id: "language", title,
      // Changing menus never changes the dictation choice.
      hint: hint(app.say.say("language.note"), app.say.language === "he" && app.say.say("language.hebrew")),
      control: choiceWord({
        name: title, does: "language", choice: app.say.language,
        // The languages of the system are first, each under its own name.
        options: app.say.languages.map(({ code, name }) => ({ id: code, label: name, lang: code, isName: true })),
        choose: (code) => attempt("set_language", { code }),
      }),
    });
  });
}

function login() {
  async function turn(enabled) {
    try {
      await invoke("set_start_at_login", { enabled });
      Object.assign(app, { startsAtLogin: enabled, loginProblem: null });
    } catch (problem) {
      // The system can refuse. The switch goes back, and the row says why.
      Object.assign(app, { startsAtLogin: await invoke("start_at_login").catch(() => !enabled), loginProblem: problem });
      announce(line(problem));
    }
    tell("startsAtLogin");
  }
  return turnRow({
    id: "login", title: app.platform.os === "linux" ? "startup.linux" : "startup.windows", isOn: () => app.startsAtLogin, turn,
    // Without a tray there is nothing it could wait in.
    says: () => line(app.loginProblem) || (app.platform.tray ? app.say.say("startup.note") : null),
  });
}

// ---------- the speech model ----------

function speechModel() {
  const drawn = part(make("div"));
  const state = () => modelState(app.model, app.download);
  let bar = null;
  let figure = null;
  let last = state();

  function paint() {
    const now = state();
    const hadFocus = drawn.host.contains(document.activeElement);
    drawn.draw([now, line(app.model.detail), app.model.downloadBytes, app.download?.isStalled], () => {
      const title = app.say.label("voice.title");
      if (now === "coming") {
        bar = progress(app.say.say("voice.progressLabel"));
        figure = make("span", { className: "figure" });
        const stopLabel = app.say.label("cancel");
        const stop = pill({ label: stopLabel, "aria-label": `${stopLabel}: ${title}`, does: "speechModel", act: () => attempt("cancel_install") });
        return settingRow({ id: "speechModel", title, hint: app.say.say(app.download.isStalled ? "voice.stalled" : "voice.downloading"), control: [figure, bar, stop] });
      }
      if (now === "ready") return settingRow({ id: "speechModel", title, hint: app.say.label("guide.languages"), control: fact(app.say.label("tray.statusReady")) });
      const actionLabel = app.say.label(modelAction(now));
      return settingRow({
        id: "speechModel", title,
        hint: hint(line(app.model.detail), app.model.downloadBytes > 0 && app.say.say("voice.size", { size: app.say.size(app.model.downloadBytes) })),
        control: pill({ label: actionLabel, "aria-label": `${actionLabel}: ${title}`, does: "speechModel", act: startDownload }),
      });
    });
    if (hadFocus && !drawn.host.contains(document.activeElement)) {
      (drawn.host.querySelector("button:not(:disabled)") ?? drawn.host.querySelector(".setting"))?.focus({ preventScroll: true });
    }
    if (now === "coming") {
      const { received, total, isStalled } = app.download;
      bar.fill(total ? received / total : 0, isStalled);
      attribute(bar, "aria-valuetext", downloadNews());
      write(figure, total ? app.say.progress(received, total) : "");
    }
    // How a download ended is said once, and not each time Settings opens.
    if (now !== last && now === "ready") announce(app.say.say("voice.ready"));
    if (now !== last && now === "problem") announce(line(app.model.detail));
    last = now;
  }
  return { node: drawn.host, paint };
}

// ---------- this computer, and this version ----------

const limits = () =>
  drawnRow(() => [limitsOf(app.notices).join()], () =>
    settingRow({ id: "limits", title: app.say.label("computer.title"), hint: hint(limitsOf(app.notices).map((notice) => app.say.say(notice))) }));

/** A row that leads to a page. */
const way = (id, page) => (frame) =>
  drawnRow(() => [], () => {
    const title = app.say.label(`settings.${id}`);
    const label = app.say.label("settings.showMe");
    return settingRow({ id, title, control: pill({ label, does: id, "aria-label": `${label}: ${title}`, act: () => frame.go(page) }) });
  });

const version = () =>
  drawnRow(() => [app.version], () =>
    settingRow({
      id: "version", title: app.say.label("settings.version"),
      control: [app.version && fact(make("bdi", { className: "can-copy", dir: "ltr" }, app.version)), pill({ label: app.say.label("about.newVersions"), title: "ramble.is", does: "version", act: () => attempt("open_new_versions") })],
    }));

const quit = () =>
  drawnRow(() => [], () =>
    settingRow({ id: "quit", title: app.say.label("tray.quit"), control: pill({ label: app.say.label("settings.quit"), "aria-label": app.say.label("tray.quit"), does: "quit", act: () => attempt("quit") }) }));

export const generalRows = {
  appearance, solid, language, login, speechModel, limits,
  howItWorks: way("howItWorks", { name: "guide" }), firstSteps: way("firstSteps", { name: "welcome", isReplay: true }), version, quit,
};
