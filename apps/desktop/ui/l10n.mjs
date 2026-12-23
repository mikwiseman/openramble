// The pages' half of the language tables.
//
// The tables live with the Rust side (src-tauri/l10n, one per language), and
// each page is sent one through the `l10n` command: every string by its id in
// the language in use, English where that language has none. A page's markup
// carries ids, never words. This module turns an id into words:
//
//   say(id, values)     a sentence, as the table writes it
//   label(id, values)   one of the app's own short labels, without trailing ellipses
//   count(id, n)        the form of a string that fits a number
//   size, progress      megabytes, in the language's own units
//   when                a date and a time
//
// A value goes in where the string has `{name}`. In a right-to-left language
// each value is kept together in its own direction, so "Ctrl+V" or "639 MB"
// inside a Hebrew sentence reads as it was written.

const PLACE = /\{([A-Za-z]+)\}/g;
const has = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
// First-strong isolate and its end: what is between them keeps its own
// direction and does not reorder its neighbours.
const ISOLATE = "\u2068";
const END = "\u2069";

// The translator owns capitalisation. A compact action or state omits
// trailing ellipses, while names and keyboard shortcuts remain intact.
export function labelCase(text) {
  return text.trim().replace(/(?:…|\.\.\.)+$/u, "").trimEnd();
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

/** `days` before the day `YYYYMMDD`, at noon, so that no clock change moves it. */
export function dayBefore(today, days) {
  return new Date(Math.floor(today / 10000), (Math.floor(today / 100) % 100) - 1, (today % 100) - days, 12);
}

/** Everything a page says, for the table it was sent. */
export function words(page) {
  const { strings, language, direction, languages } = page;
  const locale = usable(page.locale, language);
  const isolate = direction === "rtl";
  // An id no table knows is shown as it is: a hole that can be seen.
  const text = (id) => (has(strings, id) ? strings[id] : id);

  const say = (id, values) => fill(text(id), values, isolate);
  const label = (id, values) => fill(labelCase(text(id)), values, isolate);

  // To make a format takes far longer than to write a thousand times with it,
  // so each is made once. This page lives all day: a computer that moves to
  // another time zone gets new ones.
  const formats = new Map();
  const format = (Kind, options, tag = locale) => {
    const key = `${Kind.name} ${tag} ${JSON.stringify(options)} ${new Date().getTimezoneOffset()}`;
    if (!formats.has(key)) formats.set(key, new Kind(tag, options));
    return formats.get(key);
  };

  const number = (value, options) => format(Intl.NumberFormat, options).format(value);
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

  /** "40 sec", "45 min", "1.2 hr": the unit as the language writes it. */
  const minutes = (value) => {
    if (value < 1) return number(Math.round(value * 60), { style: "unit", unit: "second" });
    return value > 60
      ? number(value / 60, { style: "unit", unit: "hour", maximumFractionDigits: 1 })
      : number(Math.round(value), { style: "unit", unit: "minute" });
  };

  const knows = (Kind) => Kind.supportedLocalesOf([locale]).length > 0;
  const hasDates = knows(Intl.DateTimeFormat);
  const capital = (text) => text.charAt(0).toLocaleUpperCase(locale) + text.slice(1);
  // Numbers where the browser has no dates for the language, as in `when`.
  const inNumbers = (date) => format(Intl.DateTimeFormat, undefined, "sv").format(date);
  /** "Today" and, with -1, "Yesterday". */
  const near = (days) => {
    if (knows(Intl.RelativeTimeFormat)) return capital(format(Intl.RelativeTimeFormat, { numeric: "auto" }).format(days, "day"));
    const date = new Date();
    date.setDate(date.getDate() + days);
    return inNumbers(date);
  };

  return {
    language,
    locale,
    direction,
    languages,
    say,
    label,
    number,
    size,
    minutes,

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

    /** "Today". */
    today: () => near(0),

    /** A day: "Dec 3", or with `length` "long", "Thursday, December 3". */
    day: (date, length) => {
      if (!hasDates) return inNumbers(date);
      const parts = length === "long" ? { weekday: "long", day: "numeric", month: "long" } : { day: "numeric", month: "short" };
      return capital(format(Intl.DateTimeFormat, parts).format(date));
    },

    /** From the month of one day to that of another: "Jan – Dec 2026", or one alone, "December 2026". */
    months: (from, to) => {
      const [first, last] = [from, to].map((date) => inNumbers(date).slice(0, 7));
      if (!hasDates) return first === last ? last : `${first} – ${last}`;
      const parts = { year: "numeric", month: first === last ? "long" : "short" };
      const written = format(Intl.DateTimeFormat, parts).formatRange(from, to);
      // "янв. 2026 г. – дек. 2026 г.": a year that both share is said once.
      const year = to.getFullYear();
      return capital(written.replace(new RegExp(`^(\\p{L}+\\.?)[\\s\\p{Z}]${year}[^–—]*?([\\s\\p{Z}]*[–—].*${year})`, "u"), "$1$2"));
    },

    /** Over a day in History: "Today", "Yesterday", "Thursday, December 3", and last year "December 3, 2025". */
    dayHeading: (seconds, now = new Date()) => {
      const date = new Date(seconds * 1000);
      for (const ago of [0, 1]) {
        if (date.toDateString() === new Date(now.getFullYear(), now.getMonth(), now.getDate() - ago).toDateString()) return near(-ago);
      }
      if (!hasDates) return inNumbers(date);
      const parts = date.getFullYear() === now.getFullYear() ? { weekday: "long" } : { year: "numeric" };
      return capital(format(Intl.DateTimeFormat, { day: "numeric", month: "long", ...parts }).format(date));
    },

    /** "5:30 PM". */
    time: (seconds) => format(Intl.DateTimeFormat, { timeStyle: "short" }, hasDates ? locale : "sv").format(new Date(seconds * 1000)),

    /**
     * A date and a time, from seconds since 1970. Where the browser has no
     * dates for the language (Chrome has no Maltese), numbers: Intl would
     * fall back to English month names.
     */
    when: (seconds) => {
      const date = new Date(seconds * 1000);
      if (hasDates) return format(Intl.DateTimeFormat, { dateStyle: "medium", timeStyle: "short" }).format(date);
      const two = (part) => String(part).padStart(2, "0");
      return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} ${two(date.getHours())}:${two(date.getMinutes())}`;
    },

    /**
     * Put a string into `node` where some values are elements: a key cap in
     * the middle of a sentence. `asLabel` draws the words as a label.
     */
    into: (node, id, values = {}, asLabel = false) => {
      const template = asLabel ? labelCase(text(id)) : text(id);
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
