// The pages' half of the language tables.
//
// The tables live with the Rust side (src-tauri/l10n, one per language), and
// each page is sent one through the `l10n` command: every string by its id in
// the language in use, English where that language has none. A page's markup
// carries ids, never words. This module turns an id into words:
//
//   say(id, values)     a sentence, as the table writes it
//   label(id, values)   one of the app's own short labels, drawn in lowercase
//   count(id, n)        the form of a string that fits a number
//   size, progress      megabytes, in the language's own units
//   when                a date and a time
//
// A value goes in where the string has `{name}`. In a right-to-left language
// each value is kept together in its own direction, so "Ctrl+V" or "639 MB"
// inside a Hebrew sentence reads as it was written.

// Names spelled like ordinary words, which a label would otherwise lowercase.
const NAMES = new Set(["English", "Russian", "European", "Windows", "Linux", "X11"]);
// Names of two words, each spelled like an ordinary word.
const PHRASES = ["OpenRamble Voice", "Clean Verbatim"];

const WORD = /[\p{L}\p{N}\p{M}]+/gu;
const PLACE = /\{([A-Za-z]+)\}/g;
const has = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
// First-strong isolate and its end: what is between them keeps its own
// direction and does not reorder its neighbours.
const ISOLATE = "\u2068";
const END = "\u2069";

/**
 * How the app's own short labels are written: lowercase, in the label face.
 * A name keeps its capitals: a word with a capital inside it (OpenRamble), a
 * listed name, a listed two-word name. A label is a state or an action, never
 * a sentence in progress, so a trailing ellipsis goes too. The same rule as
 * the Mac's LabelCase.
 */
export function labelCase(text, language = "en") {
  let trimmed = text;
  for (;;) {
    if (trimmed.endsWith("…")) trimmed = trimmed.slice(0, -1);
    else if (trimmed.endsWith("...")) trimmed = trimmed.slice(0, -3);
    else break;
  }
  trimmed = trimmed.replace(/^ +| +$/g, "");

  // A two-word name stands in as a mark no word contains, and comes back as
  // it was spelled.
  const kept = [];
  for (const phrase of PHRASES) {
    if (!trimmed.includes(phrase)) continue;
    trimmed = trimmed.replaceAll(phrase, `\uE000${kept.length}\uE001`);
    kept.push(phrase);
  }
  const keepsCapitals = (word) => NAMES.has(word) || /\p{Lu}/u.test([...word].slice(1).join(""));
  let result = trimmed.replace(WORD, (word) => (keepsCapitals(word) ? word : word.toLocaleLowerCase(language)));
  kept.forEach((phrase, index) => {
    result = result.replaceAll(`\uE000${index}\uE001`, phrase);
  });
  return result;
}

/** `template` cut at its `{name}` places: text, then a name, then text... */
function cut(template) {
  return template.split(PLACE);
}

/**
 * `template` with each `{name}` replaced by its value. A place that names
 * nothing in `values` stays as written, so a missing value shows.
 */
export function fill(template, values = {}, isolate = false) {
  return cut(template)
    .map((piece, index) => {
      if (index % 2 === 0) return piece;
      if (!has(values, piece)) return `{${piece}}`;
      return isolate ? ISOLATE + values[piece] + END : String(values[piece]);
    })
    .join("");
}

/**
 * The id of the form of `id` that fits `count` in `language`.
 *
 * A string that depends on a number has one entry per form: the id, `#`, and
 * the form's name as Intl.PluralRules gives it. English has `#one` and
 * `#other`; Russian has `#one`, `#few`, `#many` and `#other`. A language with
 * no entry for the form falls to `#other`.
 */
export function formOf(strings, id, count, language) {
  const form = new Intl.PluralRules(language).select(count);
  return has(strings, `${id}#${form}`) ? `${id}#${form}` : `${id}#other`;
}

/** The tag the system gave for dates and numbers, if Intl can use it. */
function usable(locale, language) {
  try {
    return Intl.getCanonicalLocales(locale)[0] ?? language;
  } catch {
    return language;
  }
}

/** Everything a page says, for the table it was sent. */
export function words(page) {
  const { strings, language, direction, languages } = page;
  const locale = usable(page.locale, language);
  const isolate = direction === "rtl";
  // An id no table knows is shown as it is: a hole that can be seen.
  const text = (id) => (has(strings, id) ? strings[id] : id);

  const say = (id, values) => fill(text(id), values, isolate);
  const label = (id, values) => fill(labelCase(text(id), language), values, isolate);

  const number = (value, options) => new Intl.NumberFormat(locale, options).format(value);
  const megabytes = (bytes) => Math.round(bytes / 1e6);
  const gigabytes = (bytes) => bytes / 1e9;
  const inGigabytes = (bytes) => bytes >= 1e9;
  const twoPlaces = { minimumFractionDigits: 2, maximumFractionDigits: 2 };

  /** "639 MB", "1.25 GB": the unit as the language writes it. */
  const size = (bytes) => {
    if (!bytes) return "";
    return inGigabytes(bytes)
      ? number(gigabytes(bytes), { style: "unit", unit: "gigabyte", ...twoPlaces })
      : number(megabytes(bytes), { style: "unit", unit: "megabyte" });
  };

  return {
    language,
    locale,
    direction,
    languages,
    say,
    label,
    size,

    /** A string whose form depends on `n`, with `{n}` as the number. */
    count: (id, n, values) => say(formOf(strings, id, n, language), { n: number(n), ...values }),

    /** "211 of 639 MB": the unit once, when both share it. */
    progress: (received, total) => {
      if (!total) return size(received);
      const part =
        inGigabytes(received) === inGigabytes(total)
          ? inGigabytes(total)
            ? number(gigabytes(received), twoPlaces)
            : number(megabytes(received))
          : size(received);
      return say("voice.progress", { received: part, total: size(total) });
    },

    /**
     * A date and a time, from seconds since 1970. Where the browser has no
     * dates for the language (Chrome has no Maltese), numbers: Intl would
     * fall back to English month names.
     */
    when: (seconds) => {
      const date = new Date(seconds * 1000);
      if (Intl.DateTimeFormat.supportedLocalesOf([locale]).length) {
        return new Intl.DateTimeFormat(locale, { dateStyle: "medium", timeStyle: "short" }).format(date);
      }
      const two = (part) => String(part).padStart(2, "0");
      return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} ${two(date.getHours())}:${two(date.getMinutes())}`;
    },

    /**
     * Put a string into `node` where some values are elements: a key cap in
     * the middle of a sentence. `asLabel` draws the words as a label.
     */
    into: (node, id, values = {}, asLabel = false) => {
      const template = asLabel ? labelCase(text(id), language) : text(id);
      node.replaceChildren(
        ...cut(template).map((piece, index) => {
          if (index % 2 === 0) return piece;
          if (!has(values, piece)) return `{${piece}}`;
          const value = values[piece];
          if (typeof value !== "string") return value;
          return isolate ? ISOLATE + value + END : value;
        }),
      );
    },

    /**
     * Give every element under `root` the words its markup names:
     * `data-say` a sentence, `data-label` a label, and `data-say-title`,
     * `data-say-placeholder` and `data-say-aria-label` those attributes.
     */
    paint: (root) => {
      for (const node of root.querySelectorAll("[data-say]")) node.textContent = say(node.dataset.say);
      for (const node of root.querySelectorAll("[data-label]")) node.textContent = label(node.dataset.label);
      for (const attribute of ["title", "placeholder", "aria-label"]) {
        for (const node of root.querySelectorAll(`[data-say-${attribute}]`)) {
          node.setAttribute(attribute, say(node.getAttribute(`data-say-${attribute}`)));
        }
      }
    },
  };
}
