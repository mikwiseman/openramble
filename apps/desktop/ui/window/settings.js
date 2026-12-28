// Every setting on one page. Its tabs stay at the top while it scrolls: they say
// which group is read, and a click leads to one. As in SettingsPage.swift on the
// Mac. The rows are in settings-dictation.js, -privacy.js and -general.js.

import { app, attempt, refresh, tell } from "./app.js";
import { note, pageTitle, pill, scrollPage } from "./controls.js";
import { attribute, make, part, reduced, show } from "./dom.js";
import { dictationRows } from "./settings-dictation.js";
import { generalRows } from "./settings-general.js";
import { GROUPS, SETTINGS } from "./settings-list.mjs";
import { privacyRows } from "./settings-privacy.js";
import { aboutFiles, isHere, readGroup } from "./settings-rules.mjs";

const ROWS = { ...dictationRows, ...privacyRows, ...generalRows };
/** So long a row that was looked for is lit. */
const LIT = 1600;

/** Whether this computer has a setting. The search asks before it shows one. */
export const hasSetting = (id) => isHere(id, app);

/** Where the page stood when it was left: whoever comes back from a page that was opened here goes on from there. */
let stood = { top: 0, does: null };

export function settingsPage(frame) {
  const isBack = frame.place.page === frame.place.before;
  const rows = SETTINGS.map(({ id, group }) => ({ id, group, ...ROWS[id](frame) }));

  // ---------- the parts ----------
  const files = part(make("div", { className: "files" }));
  const tabs = GROUPS.map(({ id, name }, at) => {
    const tab = make("button", { type: "button", className: "tab", dataset: { does: `group-${id}` } }, app.say.label(name));
    tab.addEventListener("click", () => lead(at));
    return tab;
  });
  const bar = make("nav", { className: "tabs settings-tabs", "aria-label": app.say.label("settings") }, tabs);
  const groups = GROUPS.map(({ id, name }, at) =>
    make("section", { className: "settings-group", "aria-labelledby": `settings-${id}` },
      // The first one stands right under its tab, which has the name.
      make("h2", { id: `settings-${id}`, className: at ? "group-name" : "is-only-heard" }, app.say.label(name)),
      id === "privacy" && make("p", { className: "group-note" }, app.say.say("settings.privacyNote")),
      rows.filter(({ group }) => group === id).map(({ node }) => node)));
  const node = scrollPage("settings", pageTitle(app.say.label("settings")), files.host, bar, ...groups);

  // ---------- what is read, and where a tab leads ----------
  let read = 0;
  let isLed = false; // a way is on: the groups that pass by are not read
  let goal = 0; // where it ends
  let calm = null;
  let frameAsked = null;
  function mark(at) {
    read = at;
    tabs.forEach((tab, one) => attribute(tab, "aria-current", one === at ? "true" : null));
  }
  function follow() {
    frameAsked = null;
    const { top, bottom } = bar.getBoundingClientRect();
    // A page that has just come is still a few pixels under its place.
    bar.classList.toggle("is-stuck", top <= node.getBoundingClientRect().top + 5 && node.scrollTop > 0);
    if (isLed) return;
    const isAtEnd = node.scrollTop + node.clientHeight >= node.scrollHeight - 2;
    const now = readGroup(groups.map((group) => group.getBoundingClientRect().top), bottom + 1, isAtEnd);
    if (now !== read) mark(now);
  }
  function arriveSoon() {
    clearTimeout(calm);
    calm = setTimeout(() => {
      isLed = false;
      // Somebody scrolled meanwhile and stopped elsewhere.
      if (Math.abs(node.scrollTop - goal) > 2) follow();
    }, 300);
  }
  node.addEventListener("scroll", () => {
    if (isLed) arriveSoon();
    frameAsked ??= requestAnimationFrame(follow);
  }, { passive: true });

  function go(top, isMoving = true) {
    isLed = true;
    goal = Math.max(0, Math.min(top, node.scrollHeight - node.clientHeight));
    arriveSoon();
    node.scrollTo({ top: goal, behavior: isMoving && !reduced.matches ? "smooth" : "instant" });
  }
  /** Where something stands on the page, however far that is scrolled. */
  const topOf = (one) => one.getBoundingClientRect().top - node.getBoundingClientRect().top + node.scrollTop;
  function lead(at) {
    mark(at);
    go(at ? topOf(groups[at]) - bar.offsetHeight : 0);
  }

  // ---------- the setting that was looked for ----------
  let dark = null;
  let lit = null;
  function putOut() {
    clearTimeout(dark);
    lit?.classList.remove("is-found");
    lit = null;
  }
  function point(isMoving) {
    const id = frame.pointedSetting;
    if (!id) return;
    frame.pointedSetting = null;
    const row = hasSetting(id) && node.querySelector(`[data-setting="${CSS.escape(id)}"]`);
    if (!row) return;
    mark(GROUPS.findIndex((group) => group.id === SETTINGS.find((setting) => setting.id === id).group));
    go(topOf(row) - (node.clientHeight - row.offsetHeight) / 2, isMoving);
    (row.querySelector("button:not(:disabled), input:not(:disabled)") ?? row).focus({ preventScroll: true });
    putOut();
    row.getBoundingClientRect(); // so that one that is lit already is lit anew
    row.classList.add("is-found");
    lit = row;
    dark = setTimeout(putOut, LIT);
  }

  // ---------- files that were damaged ----------
  function paintFiles() {
    const said = aboutFiles(app.notices);
    files.draw(said, () => said.map((notice) => note(app.say.say(notice), { control: pill({ icon: "il-close", title: app.say.label("stats.close"), kind: "quiet", does: `away-${notice}`, act: () => putAway(notice) }) })));
    show(files.host, said.length);
  }
  function putAway(notice) {
    app.notices = app.notices.filter((one) => one !== notice);
    attempt("put_notice_away", { notice });
    paintFiles();
    tell("notices");
    (files.host.querySelector("button") ?? tabs[read]).focus({ preventScroll: true });
  }

  function paint(changed) {
    paintFiles();
    for (const { id, node: row, paint: draw } of rows) {
      const isShown = hasSetting(id);
      if (isShown) draw();
      show(row, isShown);
    }
    if (changed.has("pointedSetting")) point(true);
    // Something may have been plugged in or allowed while another window was in front.
    if (changed.has("focus") && app.isFocused) askAboutMicrophones();
  }
  function askAboutMicrophones() {
    refresh.microphone();
    refresh.microphones();
    refresh.model();
  }

  mark(0);
  paint(new Set());
  for (const name of ["voiceLock", "notices", "devices"]) refresh[name]();
  askAboutMicrophones();
  // It has its places once it is on the sheet.
  let isOpen = true;
  queueMicrotask(() => {
    if (!isOpen) return;
    if (isBack) node.scrollTop = stood.top;
    follow();
    point(false);
  });

  return {
    node,
    paint,
    land() {
      const from = isBack && stood.does && node.querySelector(`[data-does="${CSS.escape(stood.does)}"]`);
      (from || tabs[read]).focus({ preventScroll: true });
    },
    close() {
      stood = { top: node.scrollTop, does: node.contains(document.activeElement) ? document.activeElement.dataset.does : null };
      isOpen = false;
      clearTimeout(calm);
      cancelAnimationFrame(frameAsked);
      putOut();
      for (const row of rows) row.close?.();
    },
  };
}
