// One family of controls, the same as on the Mac. A pill is pressed. An
// underlined word is changed. A switch is on or off. A row goes somewhere. A
// text tab shows the same thing another way.
//
// `does` names a control, so that it has the keyboard again when its page was
// drawn anew, and so that a test finds it.

import { app, askDesktop, setHotkey } from "./app.js";
import { attribute, make, own, sign } from "./dom.js";
import { isActionKey, isTypedKey } from "./keys.mjs";
import { KEYS } from "./settings-rules.mjs";

// ---------- a pill is pressed ----------

/**
 * `kind` is "ink" for the one thing a page is for, "soft", or "quiet". With
 * `icon` and no `label` it is round, and `title` is its name.
 */
export function pill({ label, title, icon, kind = "soft", isLarge, isDanger, isDisabled, does, act, ...more }) {
  const button = make(
    "button",
    {
      type: "button",
      className: `pill is-${kind}${label ? "" : " is-round"}${isLarge ? " is-large" : ""}${isDanger ? " is-danger" : ""}`,
      title: title ?? undefined,
      "aria-label": label ? undefined : title,
      disabled: Boolean(isDisabled),
      dataset: { does },
      ...more,
    },
    icon && sign(icon),
    label && make("span", {}, label),
  );
  if (act) button.addEventListener("click", (event) => act(button, event));
  return button;
}

/** Held for so long, a button that shows something shows it only until it is let go. */
const HELD = 400; // milliseconds

/**
 * A pill that shows something: with a click for good, which `act` does, and
 * while it is held only until it is let go. `peek(true)` shows it and
 * `peek(false)` hides it again. A key and a screen reader click.
 */
export function peekPill({ peek, act, ...more }) {
  const button = pill({ ...more, act: (_, event) => event.detail || act() });
  button.addEventListener("pointerdown", (press) => {
    if (!press.isPrimary || press.button !== 0) return;
    const box = button.getBoundingClientRect();
    const isIn = ({ clientX: x, clientY: y }, { left, top, right, bottom }) => x >= left && x <= right && y >= top && y <= bottom;
    // What it shows may push the button away from under the hand, and still hears of it.
    button.setPointerCapture(press.pointerId);
    const ends = new AbortController();
    async function end(isKept) {
      if (ends.signal.aborted) return;
      ends.abort();
      if (isKept) await act(); // what could not be kept is hidden again
      peek(false);
    }
    const listen = (name, then) => addEventListener(name, then, { capture: true, signal: ends.signal });
    listen("pointerup", (event) => end(event.timeStamp - press.timeStamp < HELD && isIn(event, box)));
    // Nothing stays shown when nobody holds it any more, or looks at something else.
    listen("pointermove", (event) => !isIn(event, new DOMRect(0, 0, innerWidth, innerHeight)) && end());
    listen("blur", (event) => event.target === window && end()); // and not of a control
    for (const name of ["pointercancel", "lostpointercapture"]) listen(name, () => end());
    peek(true);
  });
  return button;
}

/** Copies what `text()` gives, and says for a moment that it did. `copy` does it and gives back whether it worked. */
export function copyPill({ label, copied, kind = "ink", does = "copy", act }) {
  let calm = null;
  const button = pill({
    label, kind, does,
    act: async () => {
      if (!(await act())) return;
      button.lastChild.textContent = copied;
      announce(copied);
      clearTimeout(calm);
      calm = setTimeout(() => (button.lastChild.textContent = label), 1400);
    },
  });
  return button;
}

let spokenFrame = 0;
/** Said by a screen reader, and shown nowhere. */
export function announce(text) {
  const voice = document.getElementById("spoken");
  if (!voice) return;
  cancelAnimationFrame(spokenFrame);
  voice.textContent = "";
  if (!text) return;
  spokenFrame = requestAnimationFrame(() => {
    spokenFrame = 0;
    voice.textContent = text;
  });
}

// ---------- a menu ----------

let opened = null;
export const closeMenu = () => opened?.close();

/** Puts a panel beside `anchor`, under it or, where there is no room, above. */
function float(anchor, panel, { above = false, end = false } = {}) {
  closeMenu();
  const from = anchor;
  document.body.append(panel);
  const at = anchor.getBoundingClientRect();
  const { offsetWidth: width, offsetHeight: height } = panel;
  const gap = 8;
  const isRight = (app.say.direction === "rtl") !== end;
  const left = isRight ? at.right - width : at.left;
  const hasRoom = above ? at.top - gap - height >= gap : at.bottom + gap + height <= innerHeight - gap;
  const isAbove = above ? hasRoom || at.top > innerHeight - at.bottom : !hasRoom && at.top > innerHeight - at.bottom;
  panel.style.left = `${Math.max(gap, Math.min(left, innerWidth - width - gap))}px`;
  if (isAbove) panel.style.bottom = `${innerHeight - at.top + gap}px`;
  else panel.style.top = `${at.bottom + gap}px`;
  panel.style.maxHeight = `${(isAbove ? at.top : innerHeight - at.bottom) - gap * 2}px`;
  const opens = panel.getAttribute("role") === "menu" && from.getAttribute("aria-haspopup") === "menu"; // a question is not a menu of its button
  if (opens) attribute(from, "aria-expanded", "true");
  const outside = (event) => {
    if (panel.contains(event.target)) return;
    close();
    // The press that puts it away does not open it again.
    if (from.contains(event.target)) from.addEventListener("click", (click) => click.stopImmediatePropagation(), { once: true, capture: true });
  };
  const close = (isBack = false) => {
    if (opened?.panel !== panel) return;
    opened = null;
    panel.remove();
    if (opens) attribute(from, "aria-expanded", "false");
    removeEventListener("pointerdown", outside, true);
    removeEventListener("resize", away);
    removeEventListener("blur", away);
    if (!isBack) return;
    // A question may have opened over a correction, or its opener may have been drawn anew.
    const dialog = document.querySelector('[aria-modal="true"]');
    const opener = from.under ?? from; // a menu at the pointer has only a place
    const does = opener.dataset?.does;
    const back = opener.isConnected ? opener : does && document.querySelector(`[data-does="${CSS.escape(does)}"]`);
    const target = dialog && !dialog.contains(back) ? dialog.querySelector("input") : back;
    (target ?? document.getElementById("sheet"))?.focus({ preventScroll: true });
  };
  const away = () => close();
  addEventListener("pointerdown", outside, true);
  addEventListener("resize", away);
  addEventListener("blur", away);
  opened = { panel, close };
  return close;
}

/**
 * Opens a menu at `anchor`. An item is `{ label, act }` and may have `isChosen`
 * (true or false: one choice out of a few), `hint` under it, `keys` beside it,
 * `lang`, `isDanger`, `isDisabled`. `null` among the items is a line.
 * `at` is a place `{ x, y }` for a menu of the right mouse button.
 */
export function openMenu(anchor, items, { name, above, end, at } = {}) {
  const host = make("div", { className: "menu", role: "menu", "aria-label": name });
  // The menu of the right mouse button hangs from the pointer.
  if (at) anchor = pointAt(at, anchor);
  let close = () => {};
  const buttons = items
    .filter((item, index) => item || (index && items[index - 1] && items.slice(index).some(Boolean)))
    .map((item) => {
      if (!item) return host.appendChild(make("hr"));
      const isChoice = item.isChosen !== undefined;
      const keysId = item.keys && `menu-keys-${(names += 1)}`;
      const button = make(
        "button",
        {
          type: "button", className: `menu-item${item.isDanger ? " is-danger" : ""}`, tabIndex: -1, disabled: Boolean(item.isDisabled), lang: item.lang,
          role: isChoice ? "menuitemradio" : "menuitem", "aria-checked": isChoice ? String(item.isChosen) : undefined, "aria-describedby": keysId, dataset: { does: item.does },
        },
        items.some((one) => one?.isChosen !== undefined) && make("span", { className: "menu-tick", "aria-hidden": "true" }, item.isChosen && sign("il-check")),
        make("span", { className: "menu-words" }, item.isName ? own(item.label) : item.label, item.hint && make("small", {}, item.hint)),
        item.keys && make("kbd", { id: keysId, "aria-hidden": "true" }, item.keys),
      );
      button.addEventListener("click", () => {
        close(true);
        item.act?.();
      });
      button.addEventListener("pointermove", () => button.focus({ preventScroll: true }));
      return host.appendChild(button);
    })
    .filter((node) => node.localName === "button" && !node.disabled);
  close = float(anchor, host, { above, end });
  let typed = "";
  let typedAt = 0;
  host.addEventListener("keydown", (event) => {
    if (!isActionKey(event) && !isTypedKey(event)) return;
    const now = buttons.indexOf(document.activeElement);
    const to = { ArrowDown: now + 1, ArrowUp: now < 0 ? -1 : now - 1, Home: 0, End: -1 }[event.key];
    if (to !== undefined) buttons.at(to % buttons.length)?.focus();
    else if (event.key === "Escape" || event.key === "Tab") close(true);
    else if (isTypedKey(event)) {
      typed = event.timeStamp - typedAt < 700 ? typed + event.key : event.key;
      typedAt = event.timeStamp;
      buttons.find((one) => one.textContent.trim().toLocaleLowerCase().startsWith(typed.toLocaleLowerCase()))?.focus();
    } else return;
    event.preventDefault();
    event.stopPropagation();
  });
  (buttons.find((one) => one.getAttribute("aria-checked") === "true") ?? buttons[0])?.focus({ preventScroll: false });
}
function pointAt({ x, y }, under) {
  return { under, getBoundingClientRect: () => new DOMRect(x, y - 6, 0, 0), contains: () => false, setAttribute() {}, removeAttribute() {}, getAttribute: () => null };
}

/**
 * Asks before something that cannot be undone, or that a person should know
 * first: a small panel at `anchor` with a sentence and two buttons.
 */
export function ask(anchor, { title, text, yes, no = app.say.label("cancel"), isDanger, above, act }) {
  const askId = (names += 1);
  const titleId = title ? `ask-title-${askId}` : undefined;
  const paragraphs = [text].flat().filter(Boolean).map((one) => make("p", {}, one));
  const descId = paragraphs.length ? `ask-text-${askId}` : undefined;
  const go = pill({ label: yes, kind: "ink", isDanger, does: "yes", act: () => (close(true), act()) });
  const stay = pill({ label: no, kind: "quiet", does: "no", act: () => close(true) });
  const panel = make("div", {
    className: "menu asks", role: "alertdialog", "aria-modal": "true",
    "aria-labelledby": titleId, "aria-label": titleId ? undefined : paragraphs[0]?.textContent, "aria-describedby": descId, tabIndex: -1,
  },
    title && make("h2", { id: titleId }, title),
    paragraphs.length > 0 && make("div", { id: descId }, ...paragraphs),
    make("div", { className: "asks-foot" }, stay, go));
  const close = float(anchor, panel, { above });
  panel.addEventListener("keydown", (event) => {
    if (!isActionKey(event)) return;
    if (event.key === "Escape") close(true);
    else if (event.key === "Tab") (document.activeElement === go ? stay : go).focus();
    else return;
    event.preventDefault();
    event.stopPropagation();
  });
  (isDanger ? stay : go).focus();
}

/** Three dots: the rest of what can be done here. `items()` is asked when it opens. */
export const morePill = ({ items, kind = "soft", title = app.say.say("window.more"), does = "more", above }) =>
  pill({ icon: "il-more", title, kind, does, "aria-haspopup": "menu", "aria-expanded": "false", act: (button) => openMenu(button, items(), { name: title, above }) });

// ---------- an underlined word is changed ----------

/**
 * A word with a line under it: a click opens what it can be instead. `name`
 * says what it stands for, and `items()` is asked when it opens.
 */
export function changeWord({ value, name, items, does, isName, isDisabled }) {
  const word = make("button", {
    type: "button", className: "change", "aria-haspopup": "menu", "aria-expanded": "false", "aria-label": `${name}: ${value}`, title: name, disabled: Boolean(isDisabled), dataset: { does },
  }, isName ? own(value) : value);
  word.addEventListener("click", () => openMenu(word, items(), { name }));
  return word;
}

/** The same for one choice out of a few: `options` are `{ id, label, hint }`. */
export function choiceWord({ name, options, choice, choose, does, isDisabled }) {
  const chosen = options.find(({ id }) => id === choice) ?? options[0];
  return changeWord({
    value: chosen.label, name, does, isDisabled, isName: chosen.isName,
    items: () => options.map(({ id, ...option }) => ({ ...option, isChosen: id === chosen.id, act: () => id !== chosen.id && choose(id) })),
  });
}

/** What the dictation key can be instead. Where a desktop gives the keys, others are chosen in its own window. */
export const keyItems = () =>
  app.hotkey.id === "desktop"
    ? [{ label: app.say.label("key.others"), does: "key-others", act: () => askDesktop(true) }]
    : KEYS.map((id) => ({ label: app.say.say(`key.${id}`), isChosen: id === app.hotkey.id, does: `key-${id}`, act: () => id !== app.hotkey.id && setHotkey(id) }));

/** Has the desktop ask. Its windows stand in front of this one until they are answered. */
export const askPill = () =>
  pill({
    label: app.say.label("setup.allow"), kind: "ink", does: "ask-desktop",
    async act(button) {
      button.disabled = true;
      await askDesktop();
      button.disabled = false;
    },
  });

// ---------- a text tab shows the same thing another way ----------

/** `options` are `{ id, label }`. More nodes can stand at the end, such as three dots. */
export function textTabs({ name, options, choice, choose, isSmall, does = "tab" }, ...more) {
  return make("div", { className: `tabs${isSmall ? " is-small" : ""}`, role: "group", "aria-label": name },
    options.map(({ id, label }) => {
      const tab = make("button", { type: "button", className: "tab", "aria-pressed": String(id === choice), dataset: { does: `${does}-${id}` } }, label);
      tab.addEventListener("click", () => id !== choice && choose(id));
      return tab;
    }), ...more);
}

// ---------- rows and fields ----------

let names = 0;
/** One setting: its name, a hint under it where the name is not enough, and what changes it. */
export function settingRow({ id, title, hint, control = [], className = "" }) {
  const hintId = hint ? `setting-hint-${(names += 1)}` : undefined;
  const controls = [control].flat().filter((one) => one !== undefined && one !== null && one !== false);
  if (hintId) {
    for (const one of controls) {
      if (one?.nodeType === 1 && ["button", "input", "select", "textarea"].includes(one.localName) && !one.getAttribute("aria-describedby")) {
        one.setAttribute("aria-describedby", hintId);
      }
    }
  }
  return make("div", { className: `setting ${className}`.trim(), dataset: { setting: id }, tabIndex: -1 },
    make("div", { className: "setting-name" }, make("span", {}, title), hint && make("small", { id: hintId }, hint)),
    make("div", { className: "setting-control" }, controls));
}
/** A setting that is on or off. A click anywhere on the row turns it. */
export function switchRow({ id, title, hint, isOn, turn, isDisabled }) {
  const name = `switch-${(names += 1)}`;
  const box = make("input", { type: "checkbox", className: "switch", checked: Boolean(isOn), disabled: Boolean(isDisabled), role: "switch", "aria-labelledby": name, "aria-describedby": hint ? `${name}-hint` : undefined, dataset: { does: id } });
  box.addEventListener("change", () => turn(box.checked, box));
  return make("label", { className: "setting", dataset: { setting: id } },
    make("span", { className: "setting-name" }, make("span", { id: name }, title), hint && make("small", { id: `${name}-hint` }, hint)),
    make("span", { className: "setting-control" }, box));
}

/** A field to write in: a well with room round the words. */
export const well = ({ name, placeholder = name, value = "", does, ...more }) =>
  make("input", { type: "text", className: "well", "aria-label": name, placeholder, value, autocomplete: "off", spellcheck: false, dataset: { does }, ...more });

/** The key of the keyboard, as it is drawn: which side, and what is printed on it. */
export const keyCap = (name = app.say.say(`key.${app.hotkey?.id ?? "rightControl"}`)) => make("kbd", { className: "cap" }, name);

// ---------- a page ----------

export const pageTitle = (text) => make("h1", { className: "title" }, text);
/** A page that scrolls: its words under one another, no wider than can be read. */
export const scrollPage = (className, ...inside) => make("div", { className: `page ${className}` }, make("div", { className: "column" }, ...inside));

/** Something is wrong here, or asks to be known: a sign and a sentence, and what helps. */
export const note = (text, { icon = "need", control } = {}) =>
  make("div", { className: "note" }, icon && make("i", { className: `sg ${icon}`, "aria-hidden": "true" }), make("span", {}, text), control);

/** Ten blocks that fill one after another. */
export function progress(name) {
  const bar = make("span", { className: "prog", role: "progressbar", "aria-label": name, "aria-valuemin": 0, "aria-valuemax": 100 }, Array.from({ length: 10 }, () => make("i", { "aria-hidden": "true" })));
  /** `fraction` is 0...1. */
  bar.fill = (fraction, isStalled = false) => {
    const tenths = Math.max(0, Math.min(1, fraction || 0)) * 10;
    [...bar.children].forEach((block, index) => {
      block.classList.toggle("on", index < Math.floor(tenths));
      const isPart = index === Math.floor(tenths) && tenths % 1 > 0;
      block.classList.toggle("part", isPart);
      block.style.setProperty("--p", isPart ? (tenths % 1).toFixed(3) : "0");
    });
    bar.classList.toggle("is-stalled", isStalled);
    attribute(bar, "aria-valuenow", Math.round(tenths * 10));
  };
  bar.fill(0);
  return bar;
}

/** Hours, minutes and seconds of a sound: "0:31", "12:05", "1:02:03". */
export function clock(seconds) {
  const total = Math.max(0, Math.floor(seconds || 0));
  const two = (n) => String(n).padStart(2, "0");
  const [h, m, s] = [Math.floor(total / 3600), Math.floor((total % 3600) / 60), total % 60];
  return h ? `${h}:${two(m)}:${two(s)}` : `${m}:${two(s)}`;
}
