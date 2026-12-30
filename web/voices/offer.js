// The offer after a game: share what was read, or keep it. It is for people whom
// nobody invited, so it asks for no name and no drawn signature. README.md says
// what may be shared and why the page reads as it does.

import { el, pill } from "./dom.js";
import { agreement, filled, fitting, give, LETTER, pack, shareable } from "./parcel.js";

/**
 * Shows the offer. `texts` is texts/offer.json, `place` is place.json, `person`
 * a number made only for sharing, and `show` puts a page on the screen, as in
 * app.js. Calls `shared(takes)` when the file was given away, and `kept()` when
 * the person said no or is done, or when there is nothing to share.
 */
export function offer({ takes, texts, language, place, person, number, before, soundOf, show, shared, kept }) {
  const words = texts[language];
  const part = fitting(shareable(takes), LETTER);
  if (!part.length) return kept();
  const values = { ...words.blank, ...place[language], count: part.length };
  const section = ([head, text]) => el("section", {}, el("h3", {}, head), el("p", {}, filled(text, values)));
  const hint = el("p", { class: "hint", role: "status" });
  const tick = el("input", { type: "checkbox", onchange: ready });
  const yes = el("button", { type: "button", class: "pill is-ink", onclick: hand, disabled: true }, words.yes);
  let parcel = null;

  /** The system's sheet opens only right after a press, so the file is made with the tick. */
  async function ready() {
    parcel = null;
    yes.disabled = true;
    if (!tick.checked) return;
    const agreed = { version: texts.version, language, text: agreement(words, values), time: new Date().toISOString() };
    try {
      const made = await pack({ person, number, agreed, isTry: place.try, takes: part, before, soundOf });
      if (tick.checked) parcel = made;
    } catch {
      hint.textContent = words.broken;
    }
    yes.disabled = !parcel;
  }

  async function hand() {
    const how = await give(parcel, words.save).catch(() => { hint.textContent = words.broken; });
    if (!how) return;
    await shared(part);
    const isSaved = how === "save";
    const letter = `mailto:${values.contact}?subject=${encodeURIComponent(words.subject)}`;
    show("grows", {
      inside: [el("h1", {}, words[isSaved ? "savedTitle" : "sharedTitle"]), el("p", { class: "say" }, filled(words[isSaved ? "saved" : "shared"], { ...values, file: parcel.name }))],
      acts: [isSaved ? el("a", { class: "pill is-ink", href: letter }, words.letter) : null, pill(words.done, kept, isSaved ? "" : "is-ink")].filter(Boolean),
    });
  }

  show("reads", {
    inside: [
      el("h1", {}, words.title),
      el("p", { class: "say" }, words.lead),
      el("article", { class: "paper" }, words.parts.map(section)),
      el("details", { class: "paper" }, el("summary", {}, words.more), words.details.map(section)),
      el("div", { class: "signs" }, el("label", { class: "tick" }, tick, words.tick), el("p", { class: "how" }, words.signs),
        el("div", { class: "row" }, yes, pill(words.no, kept)), hint),
    ],
  });
}
