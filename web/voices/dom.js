// The few things every page here is made of.

/** The name of a drawing's elements. It is only a name, and nobody asks it for anything. */
export const SVG = "http://www.w3.org/2000/svg";

/** An element: `el("p", { class: "say" }, "words", another)`. */
export function el(name, traits = {}, ...inside) {
  const made = document.createElement(name);
  for (const [trait, value] of Object.entries(traits)) {
    if (value === undefined || value === false) continue;
    if (trait.startsWith("on")) made.addEventListener(trait.slice(2), value);
    else made.setAttribute(trait, value === true ? "" : value);
  }
  made.append(...inside.flat().filter((one) => one !== null && one !== undefined));
  return made;
}

export const pill = (words, onclick, kind = "") => el("button", { type: "button", class: `pill ${kind}`, onclick }, words);

/**
 * A sentence with parts that are elements: `fill("Play {sound}.", { sound: word })`.
 */
export const fill = (text, values) => text.split(/(\{\w+\})/).filter(Boolean).map((part) => {
  const name = /^\{(\w+)\}$/.exec(part)?.[1];
  return name && name in values ? values[name] : part;
});

let menu = null;
function shut() {
  menu?.remove();
  menu = null;
}
addEventListener("pointerdown", (event) => { if (menu && !menu.contains(event.target)) shut(); }, true);
addEventListener("keydown", (event) => {
  if (!menu) return;
  if (event.key === "Escape") return shut();
  const step = { ArrowDown: 1, ArrowUp: -1 }[event.key];
  if (!step) return;
  event.preventDefault();
  const items = [...menu.querySelectorAll("button")];
  items[(items.indexOf(document.activeElement) + step + items.length) % items.length].focus();
});

/** Stands a menu or a question beside `anchor`, on the screen as a whole. */
function stand(panel, anchor) {
  shut();
  menu = panel;
  document.body.append(panel);
  const at = anchor.getBoundingClientRect();
  const { width, height } = panel.getBoundingClientRect();
  panel.style.left = `${Math.max(8, Math.min(at.left, innerWidth - width - 8))}px`;
  panel.style.top = `${at.bottom + height + 14 < innerHeight ? at.bottom + 6 : Math.max(8, at.top - height - 6)}px`;
  panel.querySelector("button")?.focus();
}

/** Let people find their language even when the Mac speaks the other one. */
export function languageTabs(language, choose) {
  return el("div", { class: "tabs" }, [["ru", "Русский"], ["en", "English"]].map(([one, words]) =>
    el("button", { type: "button", class: "tab", lang: one, "aria-pressed": String(one === language), onclick: () => choose(one) }, words)));
}

/** An underlined word that is changed: `choices` are [value, words]. */
export function change(value, choices, then) {
  const word = el("button", { type: "button", class: "change", "aria-haspopup": "menu", onclick: () => stand(
    el("div", { class: "menu", role: "menu" }, choices.map(([one, words]) => el("button", {
      type: "button", class: "menu-item", role: "menuitemradio", "aria-checked": String(one === value),
      onclick: () => { shut(); if (one !== value) then(one); },
    }, el("span", { class: "menu-tick" }, one === value ? el("i", { class: "ic il-check" }) : null), el("span", { class: "menu-words" }, words)))),
    word,
  ) }, choices.find(([one]) => one === value)[1]);
  return word;
}

/** A question before something that can't be undone. */
export function question(anchor, { title, text, yes, no }, then) {
  stand(el("div", { class: "menu asks", role: "alertdialog", "aria-label": title }, el("strong", {}, title), el("p", {}, text),
    el("div", { class: "asks-foot" }, pill(no, shut, "is-quiet"), pill(yes, () => { shut(); then(); }, "is-danger is-ink"))), anchor);
}
