// What a person reads and talks about next. Pure: no page, no clock.

/** So many sentences are read in quiet, and as many again with music on. */
export const PART = 8;

/** The name a sentence or a topic keeps for good: what it says, in short. */
export function nameOf(language, text) {
  let sum = 2166136261;
  for (const letter of text) sum = Math.imul(sum ^ letter.codePointAt(0), 16777619) >>> 0;
  return `${language}-${sum.toString(36)}`;
}

/** One at random from those that `used` has the fewest times: `random` gives 0..<1. */
function pick(all, used, random) {
  const times = (one) => used[one.name] ?? 0;
  const least = Math.min(...all.map(times));
  const fresh = all.filter((one) => times(one) === least);
  return fresh[Math.floor(random() * fresh.length)];
}

/**
 * `count` sentences in `language` that were read the fewest times, from as many
 * different groups as there are. `sentences` is a file of texts/: a name of a
 * group, and what is in it.
 */
export function choose(sentences, language, count, used, random = Math.random) {
  const seen = { ...used };
  const times = (one) => seen[one.name] ?? 0;
  const groups = Object.values(sentences).map((texts) => texts.map((text) => ({ language, text, name: nameOf(language, text) })));
  const chosen = [];
  let turn = Math.floor(random() * groups.length);
  while (chosen.length < count) {
    const least = Math.min(...groups.flat().map(times));
    let group;
    do group = groups[turn++ % groups.length].filter((one) => times(one) === least); while (!group.length);
    const one = pick(group, seen, random);
    seen[one.name] = times(one) + 1;
    chosen.push(one);
  }
  return chosen;
}

/** The languages of the parts: half and half for a person who speaks both. */
function shares(languages, count) {
  const each = Math.ceil(count / languages.length);
  return languages.map((language, at) => [language, Math.min(each, count - at * each)]);
}

/** One topic to talk about. The language changes with every talk. */
export function topic(texts, languages, used, talks, random = Math.random) {
  const language = languages[talks % languages.length];
  const all = texts[language].topics.map(([text, ...asks]) => ({ language, text, asks, name: nameOf(language, text) }));
  return pick(all, used, random);
}

/**
 * A round: sentences in quiet, music, sentences with music, and a talk with
 * music. `texts` holds sentences and topics for each language, `used` how many
 * times each was recorded, and `talks` how many talks there were.
 */
export function round({ texts, languages, used, talks = 0, random = Math.random }) {
  const seen = { ...used };
  const read = (loud) => shares(languages, PART).flatMap(([language, count]) => {
    const chosen = choose(texts[language].sentences, language, count, seen, random);
    for (const one of chosen) seen[one.name] = (seen[one.name] ?? 0) + 1;
    return chosen.map((one) => ({ kind: "read", loud, ...one }));
  });
  return [...read(false), { kind: "music" }, ...read(true), { kind: "talk", loud: true, ...topic(texts, languages, used, talks, random) }];
}
